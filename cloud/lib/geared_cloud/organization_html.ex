defmodule GearedCloud.OrganizationHTML do
  use GearedWeb, :html

  def index(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path={~p"/o"}>
      <.page_header>Organizations</.page_header>
      <.selector organizations={@organizations} cloud={match?(%GearedCloud.Login{}, @identity)} />
    </Layouts.app>
    """
  end

  defp selector(assigns) do
    ~H"""
    <nav id="organizations" aria-label="Organizations" class="flex flex-wrap gap-3">
      <p :if={@organizations == []}>You have no organizations.</p>
      <.button :for={org <- @organizations} href={~p"/o/#{org.slug}"}>{org.name}</.button>
      <.link :if={!@cloud} href={~p"/users/log-out"} method="delete" class="text-sm underline">Log out</.link>
      <.link :if={@cloud} href={~p"/cloud/logout"} method="delete" class="text-sm underline">Log out of Cloud</.link>
    </nav>
    """
  end

  def show(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path={~p"/o"}>
      <.page_header>
        {@report.org.name}
      </.page_header>
      <.selector organizations={@organizations} cloud={match?(%GearedCloud.Login{}, @identity)} />
      <.form id="open-organization" for={@form} action={~p"/o/#{@report.org.slug}/open"}>
        <.button variant="primary">Open dashboard</.button>
      </.form>
      <.card :if={@management} id="members" title="Members">
        <div
          :for={member <- @management.members}
          id={"member-#{member.id}"}
          class="flex flex-wrap items-center gap-3 border-t border-border py-3 text-sm"
        >
          <span class="mr-auto break-all">{member.email}</span>
          <%= if member.role == "owner" do %>
            <span>Owner</span>
          <% else %>
            <.member_actions member={member} slug={@organization.slug} />
          <% end %>
        </div>
      </.card>
      <.card :if={@management} id="member-invitations" title="Invite people">
        <.form
          id="invite-member"
          for={@invite_form}
          action={~p"/o/#{@organization.slug}/invitations"}
          class="flex flex-wrap items-end gap-3"
        >
          <.input type="email" field={@invite_form[:email]} label="Email" required />
          <.input
            type="select"
            field={@invite_form[:role]}
            label="Role"
            options={Geared.Accounts.User.roles()}
          />
          <.button variant="primary">Send invitation</.button>
        </.form>
        <p class="my-3 text-sm">
          Each link works once for 48 hours. A new link cancels the previous link.
        </p>
        <h3
          :if={@management.invitations != []}
          id="pending-invitations"
          class="mb-2 text-sm font-semibold"
        >
          Pending invitations ({length(@management.invitations)})
        </h3>
        <div
          :for={invite <- @management.invitations}
          id={"invitation-#{invite.id}"}
          class="flex flex-wrap items-center gap-3 border-t border-border py-3 text-sm"
        >
          <span class="mr-auto break-all">{invite.email} ({invite.role})</span>
          <GearedCloud.InvitationStatus.status invitation={invite} />
          <.link
            id={"resend-#{invite.id}"}
            class="underline"
            method="post"
            href={~p"/o/#{@organization.slug}/invitations/#{invite.id}/resend"}
          >Resend</.link>
          <.link
            id={"revoke-#{invite.id}"}
            class="underline"
            method="delete"
            href={~p"/o/#{@organization.slug}/invitations/#{invite.id}"}
          >Revoke</.link>
        </div>
      </.card>
      <.card id="org-report" title="Sessions by team">
        <p :if={@report.rows == []}>No teams or sessions yet.</p>
        <dl class="divide-y divide-border">
          <div :for={{team, count} <- @report.rows} class="flex justify-between py-2">
            <dt>{team || "No team"}</dt><dd>{count}</dd>
          </div>
        </dl>
      </.card>
      <.card :if={@management} id="organization-history" title="Access and membership history">
        <p :if={@management.history == []} class="text-sm">
          There are no recorded events.
        </p>
        <ol class="divide-y divide-border text-sm">
          <li
            :for={event <- @management.history}
            id={"event-#{event.id}"}
            class="flex flex-wrap justify-between gap-2 py-3"
          >
            <span class="wrap-anywhere">
              {event.actor_email} {description(event)}
            </span>
            <time
              datetime={DateTime.to_iso8601(event.inserted_at)}
              class="text-muted-foreground tabular-nums"
            >
              {Calendar.strftime(event.inserted_at, "%Y-%m-%d %H:%M:%S UTC")}
            </time>
          </li>
        </ol>
      </.card>
      <.card :if={@management} id="organization-closure" title="Request closure">
        <p class="mb-4 text-sm">
          Geared immediately stops access and data ingestion for everyone in this organization.
          Geared keeps all data. Only a Geared Cloud manager can cancel the request and restore access.
        </p>
        <.form
          id="close-organization"
          for={@form}
          method="delete"
          action={~p"/o/#{@organization.slug}"}
          class="flex flex-wrap items-end gap-3"
        >
          <.input
            field={@form[:confirmation]}
            label={"Type #{@organization.slug} to confirm"}
            autocomplete="off"
            required
          />
          <.button id="request-closure" class="text-destructive">Request closure</.button>
        </.form>
      </.card>
    </Layouts.app>
    """
  end

  defp description(%{action: :opened}), do: "opened the dashboard."

  defp description(%{action: :joined, new_role: role}),
    do: "accepted an invitation and joined with the #{role} role."

  defp description(%{action: :role_changed} = event),
    do:
      "changed the role of #{event.member_email} from #{event.previous_role} to #{event.new_role}."

  defp description(%{action: :removed} = event), do: "removed #{event.member_email}."

  defp description(%{action: :ownership_transferred} = event),
    do: "transferred ownership to #{event.member_email}."

  defp member_actions(assigns) do
    assigns =
      assign(
        assigns,
        :form,
        to_form(%{"role" => assigns.member.role}, as: :member, id: "member-#{assigns.member.id}")
      )

    ~H"""
    <.form
      for={@form}
      id={"change-role-#{@member.id}"}
      method="patch"
      action={~p"/o/#{@slug}/members/#{@member.id}"}
      class="flex items-end gap-2"
    >
      <.input type="select" field={@form[:role]} label="Role" options={Geared.Accounts.User.roles()} />
      <.button>Save role</.button>
    </.form>
    <.link
      id={"transfer-#{@member.id}"}
      method="post"
      href={~p"/o/#{@slug}/members/#{@member.id}/transfer"}
      data-confirm={"Transfer ownership to #{@member.email}? You will become an admin. This action cancels all pending invitations."}
      class="underline"
    >Transfer ownership</.link>
    <.link
      id={"remove-#{@member.id}"}
      method="delete"
      href={~p"/o/#{@slug}/members/#{@member.id}"}
      data-confirm={"Remove #{@member.email} and revoke their personal tokens for this organization?"}
      class="underline"
    >Remove</.link>
    """
  end
end
