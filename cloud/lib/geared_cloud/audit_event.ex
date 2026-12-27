defmodule GearedCloud.AuditEvent do
  use Ecto.Schema
  alias Geared.Repo

  @schema_prefix "public"
  schema "organization_audit_events" do
    belongs_to :org, GearedCloud.Organization

    field :action, Ecto.Enum,
      values: [:opened, :joined, :role_changed, :removed, :ownership_transferred]

    field :actor_email, :string
    field :member_email, :string
    field :previous_role, :string
    field :new_role, :string
    timestamps(type: :utc_datetime, updated_at: false)
  end

  def opened!(org_id, email) do
    Repo.insert!(%__MODULE__{org_id: org_id, actor_email: email, action: :opened})
  end

  def joined!(invite) do
    Repo.insert!(%__MODULE__{
      org_id: invite.org_id,
      actor_email: invite.email,
      action: :joined,
      new_role: invite.role
    })
  end

  def record!(org, action, member, new_role) do
    Repo.insert!(%__MODULE__{
      org_id: org.id,
      actor_email: org.email,
      action: action,
      member_email: member.email,
      previous_role: member.role,
      new_role: new_role
    })
  end
end
