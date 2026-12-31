defmodule Geared.Notify.Digest do
  @moduledoc """
  The weekly digest of one team, or of the whole org when the team is nil.
  It follows the home page for the last 7 days:

  1. Delivered, Token cost, Human time and Agent time, with their changes from the 7 days before.
  2. The ratios on one line: changes per human hour and token cost per merge,
     with their base counts.
  3. The focus findings of the home page (`Geared.Analytics.Trim.focus/1`),
     and a link to the home page.

  The window is the 7-day range of the home page (`GearedWeb.DateRange`):
  it ends at the newest event, and when the data stops more than one day
  before `now`, the digest starts with "No data since Nov 26."
  (`GearedWeb.PageAnswer.no_data_since_text/1`). The values, base counts
  and changes are the cells of `GearedWeb.Review.period/5`, the same cells
  as the cards of the home page, so the digest says what the home page
  says for the 7-day range. The names come from `GearedWeb.Metrics`.
  """

  alias Geared.Analytics
  alias Geared.Analytics.Trim
  alias GearedWeb.{DateRange, Metrics, PageAnswer, Review}

  @totals [:deliveries, :spend, :human_hours, :agent_time]
  @ratios [:lines_merged, :leverage, :cost_per_change]

  @doc "The digest as plain data."
  def build(team, now) do
    access = %{
      teams: if(team, do: [team], else: :all),
      chosen_teams: if(team, do: [team]),
      person: nil,
      agent: nil,
      visible: :all
    }

    range =
      %{"range" => "7d"}
      |> DateRange.parse("7d", now)
      |> DateRange.put_view(access, now)

    filters = DateRange.filters(range, access, now: now)

    range_query = DateRange.query(range)
    base = Geared.Instance.base_url()

    %{period: period, extras: extras} =
      Analytics.concurrently(%{
        period: fn -> Analytics.period(filters) end,
        extras: fn -> Review.extras(filters) end
      })

    label = "The " <> DateRange.trailing(range, "7 days")
    review = Review.period(filters, range_query, label, period, extras)
    [%{cells: cells}] = review.columns
    ratio = review.answers.ratio

    %{
      team: team,
      title: if(team, do: "Geared weekly digest: #{team}", else: "Geared weekly digest"),
      no_data_since: PageAnswer.no_data_since_text(range.stopped),
      window: review.window,
      totals:
        for m <- @totals do
          c = cells[m]
          value = if is_nil(c.raw), do: "No data", else: Review.big(m, c)
          Map.merge(c, %{name: Metrics.name(m), value: value})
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
            ratio[:size] && ratio.size.warning,
            review.answers.friction[:warning]
          ],
          &(&1 in [nil, false])
        ),
      findings:
        filters
        |> Analytics.findings(period.overview)
        |> Trim.focus()
        |> Enum.map(&Map.put(&1, :url, base <> &1.link)),
      url:
        base <>
          "/?" <> URI.encode_query(Enum.reject([range: "7d", team: team], &is_nil(elem(&1, 1))))
    }
  end

  # "Delivered: 42 (↑ 12%, better)."
  defp total_line(cell), do: "#{cell.name}: #{cell.value}#{delta(cell)}."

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

  defp window(digest),
    do:
      "#{digest.window} Token cost uses agent estimates or API list prices. Your actual bill can differ."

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
      digest.no_data_since,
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
        digest.no_data_since && section(escape(digest.no_data_since)),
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
