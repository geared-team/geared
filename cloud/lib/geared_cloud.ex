defmodule GearedCloud do
  @moduledoc "Operator access and review of requests for the private beta."
  import Ecto.Query
  alias Geared.Repo
  alias GearedCloud.AccessRequest

  def pending do
    Repo.all(from r in AccessRequest, where: r.status == "pending", order_by: r.id)
  end

  def decisions do
    Repo.all(
      from r in AccessRequest,
        where: r.status != "pending",
        order_by: [desc: r.decided_at, desc: r.id],
        limit: 20
    )
  end

  def request(attrs, operator) do
    AccessRequest.changeset(attrs)
    |> Ecto.Changeset.put_change(:requested_by, operator.email)
    |> Repo.insert()
  end

  def decide(id, status, operator) when status in ["approved", "declined"] do
    pending = from r in AccessRequest, where: r.id == ^id and r.status == "pending"

    case Repo.update_all(pending,
           set: [
             status: status,
             decided_by: operator.email,
             decided_at: DateTime.utc_now(:second)
           ]
         ) do
      {1, _} -> :ok
      {0, _} -> :already_decided
    end
  end
end
