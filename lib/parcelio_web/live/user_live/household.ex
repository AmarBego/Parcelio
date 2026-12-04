defmodule ParcelioWeb.UserLive.Household do
  use ParcelioWeb, :live_view

  import ParcelioWeb.SettingsComponents
  alias Parcelio.Accounts
  alias Parcelio.Accounts.{Household, User}
  alias ParcelioWeb.HouseholdAccessController

  @member_actions %{
    "recovery" => {:recovery, "Create password reset link", "hero-key"},
    "revoke_recovery" => {:revoke_recovery, "Revoke password reset link", "hero-link-slash"},
    "promote" => {:promote, "Make administrator", "hero-shield-check"},
    "demote" => {:demote, "Change role to member", "hero-user"},
    "enable" => {:enable, "Re-enable account", "hero-check-circle"},
    "disable" => {:disable, "Disable account", "hero-pause-circle"},
    "remove" => {:remove, "Remove account", "hero-trash"}
  }

  @invitation_actions %{
    "replace" => {:replace, "Replace invitation", "hero-arrow-path"},
    "revoke" => {:revoke, "Revoke invitation", "hero-link-slash"}
  }

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Phoenix.PubSub.subscribe(Parcelio.PubSub, "household_members")
      schedule_reload()
    end

    {:ok,
     socket
     |> assign(
       page_title: "Household",
       invite_form: to_form(%{}, as: :invite),
       removal_form: to_form(%{}, as: :removal),
       password_form: to_form(%{}, as: :user),
       dialog: nil,
       resumed?: false,
       dialog_error: nil
     )
     |> stream(:members, [])
     |> stream(:invitations, [])
     |> load()}
  end

  @impl true
  def handle_params(%{"member" => id, "action" => action}, _uri, socket) do
    {:noreply, socket |> assign(resumed?: true) |> open_member_action(id, action)}
  end

  def handle_params(_, _uri, socket), do: {:noreply, socket}

  @impl true
  def handle_info(:household_members_changed, socket), do: {:noreply, load(socket)}

  def handle_info(:refresh_household, socket) do
    schedule_reload()
    {:noreply, load(socket)}
  end

  @impl true
  def handle_event("invite-form", _, socket) do
    if Accounts.administrator?(socket.assigns.current_scope) do
      {:noreply,
       socket
       |> assign(invite_form: to_form(%{}, as: :invite))
       |> show_dialog(%{kind: :invite, title: "Invite a member", trigger: "invite-member"})}
    else
      {:noreply, socket}
    end
  end

  def handle_event("invite", %{"invite" => %{"email" => email}}, socket) when is_binary(email) do
    socket = assign(socket, invite_form: to_form(%{"email" => email}, as: :invite))

    case Household.invite(socket.assigns.current_scope, email) do
      {:ok, token} ->
        {:noreply, show_link(socket, :invitation, token, String.trim(email), "invite-member")}

      {:error, reason} ->
        {:noreply, show_error(socket, reason)}
    end
  end

  def handle_event("member-action", %{"id" => id, "action" => action}, socket) do
    {:noreply, open_member_action(socket, id, action)}
  end

  def handle_event("invitation-action", %{"id" => id, "action" => key}, socket) do
    with {action, label, _icon} <- @invitation_actions[key],
         {:ok, id} <- Ecto.Type.cast(:id, id),
         %{} = invitation <-
           Enum.find(Household.invitations(socket.assigns.current_scope), &(&1.id == id)) do
      {:noreply,
       show_dialog(socket, %{
         kind: :invitation_action,
         action: action,
         label: label,
         title: label <> "?",
         detail: invitation_detail(action, invitation.email),
         record: invitation,
         danger?: action == :revoke,
         trigger: "invitation-actions-#{id}"
       })}
    else
      _ -> {:noreply, socket |> load() |> show_error(:invitation_unavailable)}
    end
  end

  def handle_event(
        "confirm-management",
        _,
        %{assigns: %{dialog: %{kind: :invitation_action} = dialog}} = socket
      ) do
    case Household.change_invitation(
           socket.assigns.current_scope,
           dialog.record.id,
           dialog.action
         ) do
      {:ok, :revoked} ->
        {:noreply, saved(socket, "Invitation revoked.")}

      {:ok, token} ->
        {:noreply, show_link(socket, :invitation, token, dialog.record.email, "invite-member")}

      {:error, reason} ->
        {:noreply, socket |> load() |> show_error(reason)}
    end
  end

  def handle_event(
        "confirm-management",
        _,
        %{assigns: %{dialog: %{kind: :member_action} = dialog}} = socket
      )
      when dialog.action != :remove do
    {:noreply, apply_member_action(socket, dialog)}
  end

  def handle_event(
        "remove-member",
        %{"removal" => %{"transfer_to" => value}},
        %{assigns: %{dialog: %{kind: :member_action, action: :remove} = dialog}} = socket
      ) do
    socket = assign(socket, removal_form: to_form(%{"transfer_to" => value}, as: :removal))

    if value == "" do
      {:noreply, show_error(socket, :choose_parcel_action)}
    else
      target = if value == "delete", do: nil, else: value
      {:noreply, apply_member_action(socket, dialog, target)}
    end
  end

  def handle_event("close-management", _, socket), do: {:noreply, close_dialog(socket)}
  def handle_event(_, _, socket), do: {:noreply, socket}

  defp open_member_action(socket, id, key) do
    scope = socket.assigns.current_scope

    with true <- Accounts.administrator?(scope),
         {action, label, _icon} <- @member_actions[key],
         {:ok, id} <- Ecto.Type.cast(:id, id),
         members = Household.members(scope),
         %{} = member <- Enum.find(members, &(&1.id == id)),
         true <- key in member_action_keys(member, protected_administrator_id(members)) do
      socket
      |> assign(removal_form: to_form(%{}, as: :removal))
      |> show_dialog(%{
        kind: :member_action,
        action: action,
        key: key,
        title: label <> "?",
        detail: member_detail(action, User.display_name(member)),
        label: label,
        record: member,
        danger?: action in [:disable, :remove, :revoke_recovery],
        trigger: "member-actions-#{id}"
      })
    else
      _ -> socket
    end
  end

  defp apply_member_action(socket, dialog, transfer_to \\ nil) do
    scope = socket.assigns.current_scope
    id = dialog.record.id

    result =
      case dialog.action do
        :recovery -> Household.issue_recovery(scope, id)
        :revoke_recovery -> Household.revoke_recovery(scope, id)
        action -> Household.change_member(scope, id, action, transfer_to)
      end

    name = User.display_name(dialog.record)

    case result do
      {:ok, token} when is_binary(token) ->
        show_link(socket, :recovery, token, name, dialog.trigger)

      {:ok, _} ->
        saved(socket, member_result(dialog.action, name))

      {:error, reason} ->
        socket |> load() |> show_error(reason)
    end
  end

  defp show_link(socket, kind, token, recipient, trigger) do
    address = HouseholdAccessController.link_url(kind)

    socket
    |> show_dialog(%{
      kind: :link,
      purpose: kind,
      title: if(kind == :invitation, do: "Invitation ready", else: "Password reset link ready"),
      detail: link_detail(kind, recipient),
      address: address,
      url:
        if(kind == :invitation,
          do: HouseholdAccessController.invitation_url(token),
          else: address
        ),
      code: token,
      trigger: trigger
    })
    |> load()
  end

  defp saved(socket, message) do
    socket |> close_dialog() |> load() |> put_flash(:info, message)
  end

  defp close_dialog(socket) do
    socket = show_dialog(socket, nil)

    if socket.assigns.resumed? do
      socket |> assign(resumed?: false) |> push_patch(to: ~p"/settings/household", replace: true)
    else
      socket
    end
  end

  defp show_dialog(socket, dialog), do: assign(socket, dialog: dialog, dialog_error: nil)

  defp show_error(socket, :recent_authentication) do
    push_navigate(socket, to: ~p"/users/log-in?confirm=household")
  end

  defp show_error(socket, reason) do
    message =
      case reason do
        :last_administrator ->
          "Your household needs at least one active administrator."

        :invalid_email ->
          "Enter a valid email address or leave the field blank."

        :already_member ->
          "This email already belongs to a household member."

        :disable_first ->
          "Disable this account before removing it."

        :choose_parcel_action ->
          "Choose what to do with this member’s shared parcels."

        :duplicate_tracking ->
          "The chosen member already tracks one of these parcels. Choose someone else or delete the shared parcels."

        :busy ->
          "A shared parcel is updating. Try again in a moment."

        :invitation_unavailable ->
          "That invitation has expired or already been used."

        :not_found ->
          "This item is no longer available. Refresh the list and try again."

        _ ->
          "This change could not be made. Try again."
      end

    if socket.assigns.dialog do
      assign(socket, dialog_error: message)
    else
      put_flash(socket, :error, message)
    end
  end

  defp load(socket) do
    scope = socket.assigns.current_scope
    members = Household.members(scope)
    administrator? = Accounts.administrator?(scope)
    protected_id = protected_administrator_id(members)
    now = DateTime.utc_now(:second)

    invitations =
      for invitation <- Household.invitations(scope) do
        Map.put(invitation, :expiry_label, relative_expiry(invitation.expires_at, now))
      end

    rows =
      for member <- members do
        Map.merge(member, %{
          actions: if(administrator?, do: member_action_keys(member, protected_id), else: []),
          protected?: member.id == protected_id
        })
      end

    socket
    |> assign(
      administrator?: administrator?,
      recent?: Accounts.recent_authentication?(scope),
      pending_invitations?: invitations != [],
      transfer_options:
        for(
          member <- members,
          member.status == :active,
          do: {"Transfer to #{User.display_name(member)}", member.id}
        )
    )
    |> then(fn socket -> if administrator?, do: socket, else: show_dialog(socket, nil) end)
    |> stream_rows(:members, rows, :member_signature)
    |> stream_rows(:invitations, invitations, :invitation_signature)
  end

  defp stream_rows(socket, name, rows, signature_key) do
    signature = :erlang.phash2(rows)

    if socket.assigns[signature_key] == signature do
      socket
    else
      socket |> assign(signature_key, signature) |> stream(name, rows, reset: true)
    end
  end

  defp protected_administrator_id(members) do
    case Enum.filter(members, &(&1.status == :active and &1.role == :administrator)) do
      [%{id: id}] -> id
      _ -> nil
    end
  end

  defp member_action_keys(%{id: id} = member, protected_id) when id == protected_id do
    recovery_actions(member)
  end

  defp member_action_keys(member, _protected_id) do
    role_action = if member.role == :administrator, do: "demote", else: "promote"

    case member.status do
      :active -> recovery_actions(member) ++ [role_action, "disable"]
      :disabled -> ["enable", role_action, "remove"]
    end
  end

  defp recovery_actions(%{recovery_pending?: true}), do: ~w(recovery revoke_recovery)
  defp recovery_actions(_), do: ["recovery"]

  defp member_action(key), do: Map.fetch!(@member_actions, key)
  defp invitation_action(key), do: Map.fetch!(@invitation_actions, key)

  defp member_detail(:recovery, name),
    do:
      "#{name} can use the link once to choose a new password. Any earlier reset link will stop working."

  defp member_detail(:revoke_recovery, name),
    do: "The outstanding reset link for #{name} will stop working."

  defp member_detail(:promote, name),
    do: "#{name} will be able to manage household accounts, invitations, and shared settings."

  defp member_detail(:demote, name),
    do: "#{name} will keep their parcels and lose access to household administration."

  defp member_detail(:enable, name),
    do: "#{name} will be able to sign in again. Tracking and alerts will resume."

  defp member_detail(:disable, name),
    do:
      "#{name} will be signed out. Their tracking and alerts will pause until the account is re-enabled."

  defp member_detail(:remove, name),
    do: "This permanently deletes #{name}’s account, private parcels, preferences, and devices."

  defp member_result(:revoke_recovery, name), do: "Password reset link for #{name} revoked."
  defp member_result(:promote, name), do: "#{name} is now an administrator."
  defp member_result(:demote, name), do: "#{name} is now a member."
  defp member_result(:enable, name), do: "#{name} can sign in again."
  defp member_result(:disable, name), do: "#{name}’s account was disabled."
  defp member_result(:remove, name), do: "#{name}’s account was removed."

  defp invitation_detail(:replace, nil),
    do: "The old link will stop working. The replacement can be used once within 24 hours."

  defp invitation_detail(:replace, email),
    do: "The old link will stop working. The replacement is for #{email} and expires in 24 hours."

  defp invitation_detail(:revoke, nil),
    do: "Anyone with this link will lose the ability to join with it."

  defp invitation_detail(:revoke, email),
    do: "The link for #{email} will stop working immediately."

  defp link_detail(:recovery, name),
    do:
      "Send the address and one-time code privately to #{name}. It expires in 30 minutes and is shown only here."

  defp link_detail(:invitation, email) when email in [nil, ""],
    do:
      "Send this link privately to the person you’re inviting. It can be used once within 24 hours."

  defp link_detail(:invitation, email),
    do: "Send this link privately to #{email}. It can be used once within 24 hours."

  attr :id, :string, required: true
  attr :label, :string, required: true
  slot :inner_block, required: true

  defp action_menu(assigns) do
    ~H"""
    <button
      id={@id}
      type="button"
      class="icon-button household-menu-trigger"
      aria-label={@label}
      aria-controls={"#{@id}-popover"}
      popovertarget={"#{@id}-popover"}
    >
      <.icon name="hero-ellipsis-horizontal" class="size-5" />
    </button>
    <div
      id={"#{@id}-popover"}
      popover="auto"
      data-household-menu={@id}
      class="household-menu"
      role="group"
      aria-label={@label}
    >
      {render_slot(@inner_block)}
    </div>
    """
  end

  attr :label, :string, default: "Cancel"
  attr :rest, :global

  defp dialog_cancel(assigns) do
    ~H"""
    <button
      id="household-dialog-cancel"
      type="button"
      class="button button-secondary"
      phx-click="close-management"
      {@rest}
    >
      {@label}
    </button>
    """
  end

  attr :dialog, :map, required: true

  defp dialog_confirmation(assigns) do
    ~H"""
    <div class="household-dialog-actions">
      <.dialog_cancel data-household-focus />
      <button
        id="confirm-household-action"
        type="button"
        class={["button", if(@dialog.danger?, do: "button-danger", else: "button-primary")]}
        phx-click="confirm-management"
        phx-disable-with="Working…"
      >
        {@dialog.label}
      </button>
    </div>
    """
  end

  defp relative_expiry(expires, now) do
    minutes = DateTime.diff(expires, now, :minute)

    cond do
      minutes >= 60 -> "In #{div(minutes + 59, 60)} hr"
      minutes >= 1 -> "In #{minutes} min"
      true -> "Under 1 min"
    end
  end

  defp timestamp(instant),
    do: Parcelio.Tracking.Time.localize(instant) |> Calendar.strftime("%-d %b, %H:%M")

  defp schedule_reload, do: Process.send_after(self(), :refresh_household, 30_000)
end
