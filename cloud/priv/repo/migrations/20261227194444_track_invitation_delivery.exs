defmodule Geared.Repo.Migrations.TrackInvitationDelivery do
  use Ecto.Migration

  def change do
    for name <- [:cloud_invitations, :member_invitations] do
      alter table(name) do
        add :delivery, :string, null: false, default: "unknown"
      end
    end
  end
end
