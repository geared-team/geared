defmodule GearedCloud.Onboarding do
  @moduledoc "Checks the first session link and the repositories that the current installation can read."
  import Ecto.Query
  alias Geared.Repo
  alias Geared.Outcomes.PullRequest
  alias GearedCloud.GitHubApp

  def linked_request do
    Repo.one(
      from p in PullRequest,
        where:
          not is_nil(p.first_session_id) and p.first_session_id != "" and not is_nil(p.synced_at),
        order_by: [desc: p.first_linked_at, desc: p.id],
        limit: 1,
        select: %{repo: p.repo, number: p.number, session: p.first_session_id}
    )
  end

  def repositories(%{installation_id: id}, page) do
    with {:ok, token, _expiry} <- GitHubApp.installation_token(id) do
      GitHubApp.repositories(token, page)
    end
  end
end
