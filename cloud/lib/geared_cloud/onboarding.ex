defmodule GearedCloud.Onboarding do
  @moduledoc "Checks the first session link for the selected organization."
  import Ecto.Query
  alias Geared.Repo
  alias Geared.Outcomes.PullRequest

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
end
