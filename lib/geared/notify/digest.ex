defmodule Geared.Notify.Digest do
  @moduledoc """
  The weekly digest of one team, or of all teams when the team is nil: the
  three answers of the home page for the last 7 days, the top 3 trim
  findings and a link to the overview.

  The answers come from `Geared.Analytics.period/1` and
  `GearedWeb.Answers.answers/3`, the same functions as the home page, so the
  digest says what the home page says for the 7-day range.
  """

  alias Geared.Analytics
  alias GearedWeb.Answers

  @answers [ratio: "Leverage", friction: "Cost", slip: "Slip"]

  @doc "The digest as plain data."
  def build(team, now) do
    filters = %{
      since: DateTime.add(now, -7 * 86_400),
      until: now,
      teams: if(team, do: [team], else: :all),
      person: nil,
      agent: nil
    }

    period = Analytics.period(filters)
    base = GearedWeb.Endpoint.url()

    {answers, findings} =
      if period.overview.withheld do
        {[withheld()], []}
      else
        answers = Answers.answers(period.overview.total, period.previous, period.context)

        {for({key, label} <- @answers, do: Map.put(answers[key], :label, label)),
         filters
         |> Analytics.findings(period.overview)
         |> Enum.take(3)
         |> Enum.map(&Map.put(&1, :url, base <> &1.link))}
      end

    %{
      team: team,
      title: "Geared weekly digest: #{team || "all teams"}",
      answers: answers,
      findings: findings,
      url:
        base <>
          "/?" <> URI.encode_query(Enum.reject([range: "7d", team: team], &is_nil(elem(&1, 1))))
    }
  end

  # The minimum group (`Geared.Analytics.Privacy`) withholds the numbers.
  defp withheld do
    %{
      label: "Leverage, Cost and Slip",
      value: "–",
      sentence:
        "#{Geared.Analytics.Privacy.too_few()}: a team in this digest has fewer than #{Geared.Analytics.Privacy.min_group_size()} people in these 7 days, so Geared shows no numbers.",
      delta: nil
    }
  end

  # The caveat of an answer, and the warning of the Leverage answer when
  # the deliveries became smaller (`GearedWeb.Answers`).
  defp warnings(a), do: Enum.reject([a[:caveat], a[:size] && a.size.warning], &is_nil/1)

  @doc "The digest as plain text."
  def text(digest) do
    answers =
      Enum.map(digest.answers, fn a ->
        Enum.join(["#{a.label}: #{a.value}#{delta(a)}", a.sentence | warnings(a)], "\n")
      end)

    findings =
      case digest.findings do
        [] -> "Nothing to trim this week."
        list -> Enum.map_join(list, "\n", &"- #{&1.title}: #{&1.detail} #{&1.url}")
      end

    Enum.join(
      [
        digest.title,
        "The last 7 days, compared with the 7 days before.",
        answers,
        "What to change:\n" <> findings,
        "Open the overview: #{digest.url}"
      ]
      |> List.flatten(),
      "\n\n"
    )
  end

  @doc "The digest as a Slack Block Kit payload. `text` is the plain-text version."
  def slack(digest) do
    answers =
      Enum.flat_map(digest.answers, fn a ->
        [
          section("*#{a.label}*: #{escape(a.value)}#{escape(delta(a))}\n#{escape(a.sentence)}")
          | for(w <- warnings(a), do: %{type: "context", elements: [mrkdwn(escape(w))]})
        ]
      end)

    findings =
      case digest.findings do
        [] ->
          [section("Nothing to trim this week.")]

        list ->
          Enum.map(list, &section("*<#{&1.url}|#{escape(&1.title)}>*\n#{escape(&1.detail)}"))
      end

    blocks =
      [
        # Slack refuses a header text longer than 150 characters.
        %{type: "header", text: %{type: "plain_text", text: String.slice(digest.title, 0, 150)}},
        %{
          type: "context",
          elements: [mrkdwn("The last 7 days, compared with the 7 days before.")]
        },
        answers,
        %{type: "divider"},
        section("*What to change*"),
        findings,
        section("<#{digest.url}|Open the overview>")
      ]
      |> List.flatten()
      |> Enum.reject(&is_nil/1)

    %{text: text(digest), blocks: blocks}
  end

  defp delta(%{delta: {change, _tone}}), do: " (#{change} from the previous 7 days)"
  defp delta(_answer), do: ""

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
