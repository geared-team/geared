defmodule Geared.Notify.Digest do
  @moduledoc """
  The weekly digest of one team, or of the whole org when the team is nil.
  It follows the home page for the last 7 days:

  1. The three totals, Delivered (with the reverted or failed count),
     Spend and Human time, with their change from the 7 days before.
  2. The ratios on one line: changes per human hour and cost per change,
     with their base counts.
  3. The top 3 findings, and a link to the home page.

  The values, base counts and changes are the cells of
  `GearedWeb.Review.period/5`, the same cells as the cards of the home
  page, so the digest says what the home page says for the 7-day range.
  The names come from `GearedWeb.Metrics`.
  """

  alias Geared.Analytics
  alias GearedWeb.{Metrics, Review}

  @totals [:deliveries, :spend, :human_hours]
  @ratios [:leverage, :cost_per_change]

  @doc "The digest as plain data."
  def build(team, now) do
    filters = %{
      since: DateTime.add(now, -7 * 86_400),
      until: now,
      teams: if(team, do: [team], else: :all),
      chosen_teams: if(team, do: [team]),
      person: nil,
      agent: nil,
      visible: :all
    }

    range_query = %{range: "7d"}
    base = GearedWeb.Endpoint.url()

    %{period: period, extras: extras} =
      Analytics.concurrently(%{
        period: fn -> Analytics.period(filters) end,
        extras: fn -> Review.extras(filters) end
      })

    review = Review.period(filters, range_query, "The last 7 days", period, extras)
    [%{cells: cells}] = review.columns
    ratio = review.answers.ratio

    %{
      team: team,
      title: if(team, do: "Geared weekly digest: #{team}", else: "Geared weekly digest"),
      window: review.window,
      totals:
        for m <- @totals do
          extra = if m == :deliveries, do: Review.escaped_line(cells.escaped)
          c = cells[m]
          Map.merge(c, %{name: Metrics.name(m), value: Metrics.big(m, c.raw), extra: extra})
        end,
      ratios:
        for(m <- @ratios, cells[m].value != "–", do: Map.put(cells[m], :name, Metrics.name(m))),
      # Without changes per human hour, the answer says why and what to do,
      # as on the home page.
      notes:
        Enum.reject(
          [
            ratio.value == "–" && ratio.sentence,
            ratio[:caveat],
            ratio[:size] && ratio.size.warning
          ],
          &(&1 in [nil, false])
        ),
      findings:
        filters
        |> Analytics.findings(period.overview)
        |> Enum.take(3)
        |> Enum.map(&Map.put(&1, :url, base <> &1.link)),
      url:
        base <>
          "/?" <> URI.encode_query(Enum.reject([range: "7d", team: team], &is_nil(elem(&1, 1))))
    }
  end

  # "Delivered: 42 (↑ 12%, better), 2 of 42 changes reverted or failed."
  defp total_line(cell),
    do: "#{cell.name}: #{cell.value}#{delta(cell)}#{cell.extra && ", #{cell.extra}"}."

  defp delta(%{change: nil}), do: ""
  defp delta(%{change: change}), do: " (#{Metrics.change_text(change)})"

  # "Changes per human hour: 0.69 / h (40 changes in 58.0 h, ↑ 4%, within noise)."
  defp ratio_text(cell) do
    parts =
      [
        cell.detail,
        cell.change && Metrics.change_text(cell.change),
        cell.low_confidence &&
          Metrics.low_confidence_text(elem(cell.low_confidence, 0), elem(cell.low_confidence, 1))
      ]
      |> Enum.reject(&is_nil/1)

    paren = if parts == [], do: "", else: " (#{Enum.join(parts, ", ")})"
    "#{cell.name}: #{cell.value}#{paren}."
  end

  defp window(digest), do: "#{digest.window} Spend is at API list price."

  defp ratios(%{ratios: []}), do: nil
  defp ratios(digest), do: Enum.map_join(digest.ratios, " ", &ratio_text/1)

  @doc "The digest as plain text."
  def text(digest) do
    findings =
      case digest.findings do
        [] -> "Nothing to change this week."
        list -> Enum.map_join(list, "\n", &"- #{&1.title}: #{&1.detail} #{&1.url}")
      end

    [
      digest.title,
      window(digest),
      Enum.map_join(digest.totals, "\n", &total_line/1),
      ratios(digest),
      digest.notes != [] && Enum.join(digest.notes, "\n"),
      "What to change:\n" <> findings,
      "Open the home page: #{digest.url}"
    ]
    |> Enum.reject(&(&1 in [nil, false]))
    |> Enum.join("\n\n")
  end

  @doc "The digest as a Slack Block Kit payload. `text` is the plain-text version."
  def slack(digest) do
    findings =
      case digest.findings do
        [] ->
          [section("Nothing to change this week.")]

        list ->
          Enum.map(list, &section("*<#{&1.url}|#{escape(&1.title)}>*\n#{escape(&1.detail)}"))
      end

    totals =
      Enum.map_join(digest.totals, "\n", fn cell ->
        cell |> Map.update!(:name, &"*#{&1}*") |> total_line() |> escape()
      end)

    blocks =
      [
        # Slack refuses a header text longer than 150 characters.
        %{type: "header", text: %{type: "plain_text", text: String.slice(digest.title, 0, 150)}},
        %{type: "context", elements: [mrkdwn(escape(window(digest)))]},
        section(totals),
        (r = ratios(digest)) && section(escape(r)),
        for(n <- digest.notes, do: %{type: "context", elements: [mrkdwn(escape(n))]}),
        %{type: "divider"},
        section("*What to change*"),
        findings,
        section("<#{digest.url}|Open the home page>")
      ]
      |> List.flatten()
      |> Enum.reject(&is_nil/1)

    %{text: text(digest), blocks: blocks}
  end

  defp section(text), do: %{type: "section", text: mrkdwn(text)}
  defp mrkdwn(text), do: %{type: "mrkdwn", text: text}

  @doc "Escapes the three characters that Slack mrkdwn reads as control characters."
  def escape(text) do
    text
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
  end
end
