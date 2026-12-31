Code.require_file("../../test/test_helper.exs", __DIR__)

defmodule GearedCloud.Fixtures do
  def organization(owner, name) do
    {:ok, request} = GearedCloud.request(%{email: owner.email, organization: name}, owner)
    :ok = GearedCloud.decide(request.id, "approved", owner)
    {:ok, slug} = GearedCloud.Organizations.reserve(request)
    Geared.Repo.get_by!(GearedCloud.Organization, slug: slug)
  end
end
