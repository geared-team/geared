defmodule GearedWeb.LabelsLive do
  @moduledoc """
  Opt-in labels of the turn classes (`Geared.Analytics.TurnLabels`): a
  person labels their own recent turns, and the page compares the labels
  with the rules, in aggregate only. It is a drill page of Attention: it
  has no entry in the navigation, and the tree shows it under Attention
  (`GearedWeb.Layouts`).
  """

  use GearedWeb, :live_view

  on_mount {GearedWeb.DateRange, "90d"}

  alias Geared.Analytics.{TurnClasses, TurnLabels}

  @impl true
  def handle_params(params, _uri, socket) do
    authorize(socket, params, :team, &load/1)
  end

  defp load(socket) do
    # The agreement follows the range. The turns to label are always the
    # recent ones (`TurnLabels.recent/1`).
    filters = DateRange.filters(socket.assigns.range, socket.assigns.access)

    assign(socket,
      turns: if(person = own(socket), do: TurnLabels.recent(person), else: []),
      agreement: TurnLabels.agreement(filters)
    )
  end

  @impl true
  def handle_event("label", %{"turn" => turn, "label" => label}, socket) do
    with person when is_binary(person) <- own(socket),
         [session_id, at] <- String.split(turn, "|", parts: 2),
         {:ok, started_at} <- NaiveDateTime.from_iso8601(at),
         {:ok, _} <- TurnLabels.label(person, session_id, started_at, label) do
      {:noreply, load(socket)}
    else
      {:error, :unknown_class} -> {:noreply, put_flash(socket, :error, "Choose a class.")}
      _ -> {:noreply, put_flash(socket, :error, "You can label only your own recent turns.")}
    end
  end

  def handle_event("delete", _params, socket) do
    count = if person = own(socket), do: TurnLabels.delete_all(person), else: 0
    {:noreply, socket |> put_flash(:info, "Deleted #{count} labels.") |> load()}
  end

  # The person of the login. Before the first person exists, Geared runs
  # open and has no login, so nobody can label.
  defp own(socket) do
    case socket.assigns.current_scope.user do
      %{email: email} -> email
      nil -> nil
    end
  end

  @impl true
  def render(%{loaded: false} = assigns), do: Layouts.loading(assigns)

  def render(assigns) do
    assigns = assign(assigns, classes: TurnClasses.classes(), version: TurnClasses.version())

    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} range={@range}>
      <.page_header>
        Labels
        <:line>Label your turns</:line>
        <:subtitle>
          Tell Geared which class you meant for some of your own turns of the last {TurnLabels.days()} days. Nobody else sees your labels.
        </:subtitle>
      </.page_header>

      <details id="labels-how" class="group text-sm text-muted-foreground">
        <summary class="cursor-pointer select-none list-none hover:text-foreground">
          <.icon
            name="hero-chevron-right-micro"
            class="size-4 transition-transform group-open:rotate-90"
          /> Why label your turns?
        </summary>
        <p class="mt-2 max-w-4xl">
          Fixed rules (version {@version}) give each human turn one class, and the Attention page uses these classes. No study checks these rules yet. Your labels show how often the rules are correct. Labels are optional. Other people see only the agreement of all labels in each class.
        </p>
      </details>

      <.card id="own-turns" title="Your recent turns">
        <.empty :if={@turns == []}>
          No turns of yours in the last {TurnLabels.days()} days. Geared finds your turns by the email of your login.
        </.empty>
        <div :if={@turns != []} class="overflow-x-auto">
          <table class="w-full text-sm">
            <thead>
              <tr>
                <.th>Time</.th>
                <.th>Session</.th>
                <.th>What Geared knows</.th>
                <.th>Your class</.th>
              </tr>
            </thead>
            <tbody class="text-xs">
              <tr
                :for={{t, i} <- Enum.with_index(@turns)}
                id={"turn-#{i}"}
                class="border-t border-border align-top"
              >
                <td class="whitespace-nowrap py-2.5 pr-4 tabular-nums">
                  {Calendar.strftime(t.local, "%b %-d %H:%M")}
                </td>
                <td class="py-2.5 pr-4">
                  <.link
                    navigate={~p"/sessions/#{t.session_id}"}
                    class="font-mono hover:text-accent-ink"
                  >
                    {String.slice(t.session_id, 0, 8)}
                  </.link>
                </td>
                <td class="py-2.5 pr-4 text-muted-foreground">{Enum.join(describe(t), ". ")}.</td>
                <td class="py-2.5">
                  <%= if t.label do %>
                    <p id={"turn-#{i}-result"}>
                      You: <span class="font-semibold">{name(t.label)}</span>.
                      Rules: <span class="font-semibold">{name(t.rule_class)}</span>.
                      <span class={
                        if(t.label == t.rule_class, do: "text-success", else: "text-warning")
                      }>
                        {if t.label == t.rule_class, do: "Same", else: "Different"}
                      </span>
                    </p>
                  <% else %>
                    <.form
                      for={%{}}
                      id={"turn-#{i}-form"}
                      phx-submit="label"
                      class="flex items-center gap-2"
                    >
                      <input type="hidden" name="turn" value={"#{t.session_id}|#{t.started_at}"} />
                      <select
                        name="label"
                        aria-label="Your class for this turn"
                        class="rounded-lg border border-input bg-card px-2 py-1 text-xs"
                      >
                        <option value="" selected>Choose a class</option>
                        <option :for={{class, label, group} <- @classes} value={class}>
                          {label} ({group})
                        </option>
                      </select>
                      <.button type="submit" variant="ghost">Save</.button>
                    </.form>
                  <% end %>
                </td>
              </tr>
            </tbody>
          </table>
        </div>
        <div class="mt-3 flex flex-wrap items-center justify-between gap-2">
          <p class="text-xs text-muted-foreground">
            Geared shows the class of the rules only after you save your class, so the rules do not change your answer. Geared stores your class, the class of the rules and the version of the rules with each turn.
          </p>
          <.button
            id="delete-labels"
            phx-click="delete"
            data-confirm="Delete all your labels?"
            variant="ghost"
          >
            Delete my labels
          </.button>
        </div>
      </.card>

      <.card id="agreement" title="How often the rules agree with the labels">
        <%= cond do %>
          <% @agreement == [] -> %>
            <.empty range={@range}>No labels in this range yet.</.empty>
          <% true -> %>
            <table class="w-full text-sm">
              <thead>
                <tr>
                  <.th>Class of the rules</.th>
                  <.th numeric>Labels</.th>
                  <.th numeric>Same class</.th>
                </tr>
              </thead>
              <tbody>
                <tr :for={a <- @agreement} id={"agreement-#{a.class}"} class="border-t border-border">
                  <td class="py-2 pr-4">{a.name}</td>
                  <td :if={a.few_labels} colspan="2" class="py-2 text-right text-muted-foreground">
                    Fewer than {TurnClasses.min_turns()} labels
                  </td>
                  <td :if={!a.few_labels} class="py-2 pr-4 text-right tabular-nums">{a.labels}</td>
                  <td :if={!a.few_labels} class="py-2 text-right tabular-nums">
                    {round(a.agreement * 100)}%
                  </td>
                </tr>
              </tbody>
            </table>
        <% end %>
        <p class="mt-3 text-xs text-muted-foreground">
          For each class of the rules: the labels in the range, and the share where the person gave the same class.
        </p>
        <details id="agreement-how" class="group mt-2 text-xs text-muted-foreground">
          <summary class="cursor-pointer select-none list-none hover:text-foreground">
            <.icon
              name="hero-chevron-right-micro"
              class="size-3.5 transition-transform group-open:rotate-90"
            /> Which labels count?
          </summary>
          <p class="mt-1.5">
            Only labels of version {@version} of the rules count. A class needs {TurnClasses.min_turns()} labels. The page shows no total and no person.
          </p>
        </details>
      </.card>
    </Layouts.app>
    """
  end

  defp name(class),
    do: Enum.find_value(TurnClasses.classes(), fn {c, n, _} -> c == class && n end)

  # The features of the turn in words, without its text, which Geared
  # never has.
  defp describe(t) do
    [
      t.own_length && "Own text: #{t.own_length} characters",
      t.paste_ratio not in [nil, "none"] && "Paste: #{t.paste_ratio}",
      t.ack not in [nil, "none"] && "Short reply: #{t.ack}",
      (t.structure || []) != [] &&
        "Has: #{Enum.map_join(t.structure, ", ", &String.replace(&1, "_", " "))}",
      t.command_name && "Command: /#{t.command_name}",
      t.permission_mode == "plan" && "Plan mode",
      t.origin not in [nil, "human"] && "Started by: #{t.origin}",
      t.after_question && "After a question of the agent",
      t.previous_status == "interrupted" && "After an interrupt",
      t.after_rejection && "After a rejection",
      t.after_plan && "After a plan"
    ]
    |> Enum.filter(& &1)
    |> case do
      [] -> ["No features"]
      words -> words
    end
  end
end
