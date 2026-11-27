defmodule Geared.Analytics.TurnLabelsTest do
  # The minimum of labels is application config, so these tests do not run
  # at the same time as others.
  use Geared.DataCase, async: false

  alias Geared.Analytics.{TurnClasses, TurnLabels}

  # A typed prompt (an Instruct turn) of `who` and a turn end 60 s later.
  defp turn(session, at, who) do
    for {event, offset, extra} <- [
          {"UserPromptSubmit", 0,
           %{
             "prompt_id" => "#{session}-#{DateTime.to_unix(at)}",
             "prompt_origin" => "human",
             "permission_mode" => "default",
             "own_length" => "20-99",
             "paste_ratio" => "none",
             "paste_estimated" => false,
             "structure" => [],
             "ack" => "none"
           }},
          {"Stop", 60, %{"background_tasks" => 0, "ended_with_question" => false}}
        ] do
      Geared.Ingest.hook(
        Map.merge(
          %{"session_id" => session, "hook_event_name" => event, "user_email" => who},
          extra
        ),
        %{
          "x-geared-agent" => "claude_code",
          "x-geared-time" => "#{DateTime.to_unix(at) + offset}",
          "x-geared-team" => "platform"
        }
      )
    end
  end

  defp ago(seconds), do: DateTime.add(DateTime.utc_now(), -seconds) |> DateTime.truncate(:second)

  defp filters,
    do: %{since: ago(7 * 86_400), until: DateTime.utc_now(), teams: :all, agent: nil, person: nil}

  test "a person labels only their own recent turns" do
    turn("a", ago(3600), "ana@acme.com")
    turn("b", ago(3600), "bo@acme.com")
    old = ago(15 * 86_400)
    turn("old", old, "ana@acme.com")

    [own] = TurnLabels.recent("ana@acme.com")
    [other] = TurnLabels.recent("bo@acme.com")
    assert {own.session_id, own.label} == {"a", nil}

    # Another person's turn, a forged time and a turn older than 14 days.
    assert TurnLabels.label("ana@acme.com", "b", other.started_at, "instruct") ==
             {:error, :not_own}

    forged = NaiveDateTime.add(own.started_at, 1)
    assert TurnLabels.label("ana@acme.com", "a", forged, "instruct") == {:error, :not_own}

    assert TurnLabels.label("ana@acme.com", "old", DateTime.to_naive(old), "instruct") ==
             {:error, :not_own}

    assert TurnLabels.label("ana@acme.com", "a", own.started_at, "echo") ==
             {:error, :unknown_class}

    # The rules say Instruct, the person says Plan. A second label replaces the first.
    assert TurnLabels.label("ana@acme.com", "a", own.started_at, "plan") == {:ok, "instruct"}

    assert TurnLabels.label("ana@acme.com", "a", own.started_at, "correction") ==
             {:ok, "instruct"}

    assert [%{label: "correction", rule_class: "instruct"}] = TurnLabels.recent("ana@acme.com")
    assert [%{label: nil}] = TurnLabels.recent("bo@acme.com")

    assert [[2, "correction"]] =
             Repo.query!("SELECT version, label FROM turn_labels").rows

    assert TurnClasses.version() == 2
  end

  test "the agreement shows a class only with enough labels, also from one person" do
    min_turns(3)

    turn("a1", ago(7200), "ana@acme.com")
    turn("a2", ago(3600), "ana@acme.com")
    turn("a3", ago(1800), "ana@acme.com")

    [a3, a2, a1] = Enum.sort_by(TurnLabels.recent("ana@acme.com"), & &1.session_id, :desc)

    for t <- [a1, a2],
        do: {:ok, _} = TurnLabels.label("ana@acme.com", t.session_id, t.started_at, "instruct")

    # Two labels: no numbers.
    assert [%{class: "instruct", few_labels: true, labels: nil}] =
             TurnLabels.agreement(filters())

    {:ok, _} = TurnLabels.label("ana@acme.com", "a3", a3.started_at, "retry")

    assert [%{class: "instruct", few_labels: false, labels: 3, agreement: agreement}] =
             TurnLabels.agreement(filters())

    assert_in_delta agreement, 2 / 3, 1.0e-9

    assert TurnLabels.delete_all("ana@acme.com") == 3
    assert TurnLabels.agreement(filters()) == []
  end
end
