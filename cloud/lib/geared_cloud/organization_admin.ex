defmodule GearedCloud.OrganizationAdmin do
  @moduledoc "Manages Cloud organization status and aggregate usage."
  import Ecto.Query
  alias Geared.{Repo, Tenant}
  alias Geared.Activity.Event
  alias Geared.Ingest.Payload
  alias GearedCloud.Members
  alias GearedCloud.{IngestQuota, Operator, Organization, OrganizationStatusChange, SyncHealth}

  defp authorize(scope) do
    if is_nil(Tenant.id()) and Operator.permission(scope) == "manager",
      do: :ok,
      else: {:error, :forbidden}
  end

  defp organizations do
    from o in Organization, where: o.slug != "original"
  end

  def funnel(scope) do
    with :ok <- authorize(scope), do: GearedCloud.OrganizationActivity.funnel()
  end

  def list(scope) do
    with :ok <- authorize(scope) do
      query =
        from o in organizations(),
          left_join: m in assoc(o, :memberships),
          left_join: h in SyncHealth,
          on: h.org_id == o.id and h.outcome in [:failed, :partial],
          group_by: [o.id, h.org_id],
          order_by: [o.name, o.id],
          select: %{
            id: o.id,
            name: o.name,
            slug: o.slug,
            suspended_at: o.suspended_at,
            sync_issue: h.outcome,
            last_success_at: h.last_success_at,
            members: count(m.id)
          }

      {:ok, Repo.all(query)}
    end
  end

  def details(scope, id) do
    Repo.transact(fn ->
      with :ok <- authorize(scope),
           %Organization{} = org <-
             Repo.one(from o in organizations(), where: o.id == ^id, lock: "FOR SHARE") do
        usage = if is_nil(org.suspended_at), do: Tenant.run(org.id, &usage/0)

        history = Repo.all(history(id))

        {:ok,
         %{
           organization: org,
           usage: usage,
           history: history,
           closure_requested?: closure_requested?(history),
           activity: GearedCloud.OrganizationActivity.details(org.id, usage)
         }}
      else
        nil -> {:error, :unavailable}
        error -> error
      end
    end)
  end

  defp usage do
    counts = Repo.one(from e in Event, select: %{events: count(), last_event: max(e.time)})
    now = DateTime.utc_now()
    week = DateTime.add(now, -7, :day)
    fortnight = DateTime.add(now, -14, :day)

    payloads =
      Repo.one!(
        from p in Payload,
          select: %{
            payloads: count(),
            last_payload: max(p.inserted_at),
            recent: filter(count(), p.inserted_at >= ^week and p.inserted_at < ^now),
            previous: filter(count(), p.inserted_at >= ^fortnight and p.inserted_at < ^week)
          }
      )

    stale? =
      payloads.last_payload != nil and
        DateTime.before?(payloads.last_payload, DateTime.add(now, -48, :hour))

    counts |> Map.merge(payloads) |> Map.put(:stale?, stale?)
  end

  def update_ingest_limit(scope, id, attrs) do
    with :ok <- authorize(scope),
         %Organization{} = org <- Repo.one(from o in organizations(), where: o.id == ^id) do
      org |> IngestQuota.changeset(attrs) |> Repo.update()
    else
      nil -> {:error, :unavailable}
      error -> error
    end
  end

  def request_closure(identity, slug, confirmation) do
    Members.with_owner(identity, slug, fn org ->
      if confirmation == org.slug do
        record_status(org.id, org.email, "closure_requested")
      else
        {:error, :confirmation}
      end
    end)
  end

  def suspend(scope, id), do: change_status(scope, id, :active, "suspended")
  def reactivate(scope, id), do: change_status(scope, id, :suspended, "reactivated")

  def cancel_closure(scope, id),
    do: change_status(scope, id, :closure_requested, "closure_canceled")

  defp change_status(scope, id, expected, action) do
    Repo.transact(fn ->
      with :ok <- authorize(scope),
           %Organization{} = org <-
             Repo.one(from o in organizations(), where: o.id == ^id, lock: "FOR UPDATE"),
           ^expected <- status(org) do
        record_status(id, scope.user.email, action)
      else
        {:error, :forbidden} = error -> error
        _ -> {:error, :unavailable}
      end
    end)
  end

  defp status(%{suspended_at: nil}), do: :active

  defp status(org) do
    latest = Repo.all(from c in history(org.id), limit: 1)
    if closure_requested?(latest), do: :closure_requested, else: :suspended
  end

  defp history(id) do
    from c in OrganizationStatusChange, where: c.org_id == ^id, order_by: [desc: c.id]
  end

  defp closure_requested?([%{action: "closure_requested"} | _]), do: true
  defp closure_requested?(_), do: false

  defp record_status(id, actor, action) do
    now = DateTime.utc_now(:second)
    suspended_at = if action in ["suspended", "closure_requested"], do: now
    query = from o in organizations(), where: o.id == ^id
    {1, _} = Repo.update_all(query, set: [suspended_at: suspended_at, updated_at: now])

    Repo.insert(%OrganizationStatusChange{
      org_id: id,
      actor: actor,
      action: action,
      inserted_at: now
    })
  end
end
