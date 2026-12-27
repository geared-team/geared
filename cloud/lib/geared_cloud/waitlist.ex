defmodule GearedCloud.Waitlist do
  use Ecto.Schema
  import Ecto.Query
  alias Geared.Repo
  alias GearedCloud.{AccessRequest, Invitation}

  @cloud_list "cmy5u8lkbs9lp0lx84rgq4r23"

  schema "cloud_waitlist" do
    field :contact_id, :string
    field :email, :string
    field :event_time, :integer
    belongs_to :request, AccessRequest
  end

  def receive_event(%{"eventName" => "testing.testEvent"}), do: :ok

  def receive_event(
        %{"eventName" => name, "eventTime" => time, "contactIdentity" => %{"id" => id} = contact} =
          event
      )
      when is_integer(time) and time in 0..9_223_372_036_854_775_807 and is_binary(id) and
             byte_size(id) in 1..255 do
    case {name, event["mailingList"]} do
      {"contact.mailingList.subscribed", %{"id" => @cloud_list}} ->
        case contact["email"] do
          email when is_binary(email) and byte_size(email) in 1..160 -> record(id, time, email)
          _ -> :error
        end

      {"contact.mailingList.unsubscribed", %{"id" => @cloud_list}} ->
        record(id, time, nil)

      {name, _} when name in ["contact.deleted", "contact.unsubscribed"] ->
        record(id, time, nil)

      _ ->
        :ok
    end
  end

  def receive_event(_), do: :error

  defp record(id, time, email) do
    # A withdrawal wins a tie. Keep its timestamp to reject delayed subscriptions.
    newer =
      from w in __MODULE__,
        where:
          is_nil(w.request_id) and
            (w.event_time < ^time or (w.event_time == ^time and ^is_nil(email))),
        update: [set: [email: ^email, event_time: ^time]]

    Repo.insert_all(__MODULE__, [%{contact_id: id, event_time: time, email: email}],
      conflict_target: :contact_id,
      on_conflict: newer
    )

    :ok
  end

  defp active, do: from(w in __MODULE__, where: not is_nil(w.email) and is_nil(w.request_id))
  def list, do: Repo.all(from w in active(), order_by: [w.event_time, w.id])

  def invite(id, version, organization, actor) do
    with {:ok, request} <- Repo.transact(fn -> approve(id, version, organization, actor) end) do
      Invitation.deliver(request.id, actor)
    end
  end

  defp approve(id, version, organization, actor) do
    entry =
      Repo.one(
        from w in active(), where: w.id == ^id and w.event_time == ^version, lock: "FOR UPDATE"
      )

    if is_nil(entry), do: Repo.rollback(:unavailable)

    with {:ok, request} <-
           GearedCloud.request(%{email: entry.email, organization: organization}, actor) do
      :ok = GearedCloud.decide(request.id, "approved", actor)
      Repo.update!(Ecto.Changeset.change(entry, request_id: request.id, email: nil))
      {:ok, request}
    end
  end
end
