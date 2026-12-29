defmodule GearedCloud.Organizations do
  import Ecto.Query
  alias Geared.{Repo, Tenant}
  alias Geared.Accounts.{Team, User}
  alias Geared.Activity.SessionFacts
  alias GearedCloud.{AccessRequest, DatabaseRoles, Membership, Organization, Storage}

  def reserve(%AccessRequest{id: id}) do
    Repo.transact(fn ->
      case Repo.get_by(AccessRequest, id: id, status: "approved") do
        nil -> {:error, :not_approved}
        request -> create(request)
      end
    end)
  end

  defp create(request) do
    org =
      Repo.insert!(%Organization{
        name: request.organization,
        slug: "org-" <> Base.url_encode64(:crypto.strong_rand_bytes(10), padding: false),
        request_id: request.id
      })

    Storage.provision!(org.id)
    DatabaseRoles.create_login!(org.id)
    Repo.insert!(%Membership{org_id: org.id, role: "owner", email: request.email})

    Repo.insert!(
      %User{email: request.email, role: "admin", confirmed_at: DateTime.utc_now(:second)},
      prefix: Storage.prefix(org.id)
    )

    {:ok, org.slug}
  end

  defp accessible(%Geared.Accounts.Scope{user: %{email: email, confirmed_at: confirmed}})
       when not is_nil(confirmed) do
    if GearedCloud.WorkOS.configured?(),
      do: from(o in memberships(email), where: is_nil(o.request_id)),
      else: memberships(email)
  end

  defp accessible(%GearedCloud.Login{email: email}),
    do: from(o in memberships(email), where: not is_nil(o.request_id))

  defp accessible(_), do: from(org in memberships(""), where: false)

  defp memberships(email) do
    from org in Organization,
      join: m in assoc(org, :memberships),
      where: m.email == ^email and is_nil(org.suspended_at),
      order_by: org.name,
      select: %{id: org.id, name: org.name, slug: org.slug, role: m.role}
  end

  def owner(scope, slug) do
    Repo.one(
      from [org, m] in accessible(scope),
        where: org.slug == ^slug and not is_nil(org.request_id) and m.role == "owner",
        select_merge: %{email: m.email},
        lock: "FOR UPDATE"
    )
  end

  def member?(%GearedCloud.Login{} = login), do: Repo.exists?(accessible(login))

  def list(scope), do: Repo.all(accessible(scope))

  def snapshot(scope, slug) do
    case Repo.one(from org in accessible(scope), where: org.slug == ^slug) do
      nil ->
        {:error, :not_found}

      org ->
        id = if org.slug != "original", do: org.id
        rows = Tenant.run(id, &session_counts/0)
        {:ok, %{org: org, rows: rows}}
    end
  end

  defp session_counts do
    teams = Repo.all(from team in Team, select: team.name)
    counts = Repo.all(from s in SessionFacts, group_by: s.team, select: {s.team, count()})

    Map.new(teams, &{&1, 0})
    |> Map.merge(Map.new(counts))
    |> Enum.sort_by(fn {team, count} -> {-count, team || ""} end)
  end
end
