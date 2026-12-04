defmodule Parcelio.Notifications.FollowUpAlerts do
  @moduledoc "Schedules household reminders and rechecks their audience before delivery."
  import Ecto.Query
  import Ecto.Changeset
  alias Parcelio.{Notifications, Repo, Tracking}
  alias Parcelio.Accounts.{Scope, User}
  alias Parcelio.Notifications.{FollowUpDelivery, FollowUpNotice}
  alias Parcelio.Tracking.{FollowUp, FollowUps}

  def run do
    today = FollowUps.today()
    tomorrow = Date.add(today, 1)

    candidates =
      from f in FollowUps.eligible(),
        where:
          not f.notified and
            ((f.kind == "receive" and f.state == "open") or
               (f.kind == "pickup" and f.due_on <= ^tomorrow) or
               (f.kind == "refund" and f.state == "pending" and f.due_on <= ^today) or
               (f.kind == "dispatch" and f.due_on < ^today)),
        order_by: f.id,
        limit: 100,
        select: f.id

    Enum.each(Repo.all(candidates), &enqueue(&1, today))
    now = Tracking.now()

    jobs =
      Repo.all(
        from d in FollowUpDelivery, where: d.next_attempt_at <= ^now, order_by: d.id, limit: 20
      )

    Enum.each(jobs, &deliver(&1, now))
    :ok
  end

  defp enqueue(id, today) do
    result =
      Repo.transact(
        fn ->
          with %FollowUp{notified: false} = f <- Repo.get(FollowUp, id),
               %User{status: :active} = user <- Repo.get(User, f.recipient_id),
               %FollowUp{} = visible <- Repo.get(FollowUps.visible(Scope.for_user(user)), id),
               true <- FollowUps.due?(visible, today) do
            Repo.update!(change(f, notified: true))
            now = Tracking.now()

            n =
              Repo.insert!(%FollowUpNotice{
                follow_up_id: f.id,
                user_id: user.id,
                revision: f.revision,
                inserted_at: now
              })

            for device <- Notifications.list_devices(Scope.for_user(user)) do
              Repo.insert!(%FollowUpDelivery{
                notice_id: n.id,
                subscription_id: device.id,
                next_attempt_at: now
              })
            end

            {:ok, n}
          else
            _ -> {:ok, nil}
          end
        end,
        mode: :immediate
      )

    case result do
      {:ok, %FollowUpNotice{} = n} ->
        Phoenix.PubSub.broadcast(
          Parcelio.PubSub,
          "browser-alerts:#{n.user_id}",
          {:follow_up_notice, n.id}
        )

      _ ->
        :ok
    end
  end

  def message(scope, id) do
    with %FollowUpNotice{} = notice <- Repo.get_by(FollowUpNotice, user_id: scope.user.id, id: id),
         %FollowUp{} = f <- Repo.get(FollowUps.visible(scope), notice.follow_up_id),
         true <-
           f.recipient_id == scope.user.id and f.revision == notice.revision and
             FollowUps.due?(f, FollowUps.today()) do
      entry = FollowUps.present(f, scope)

      body =
        case f.kind do
          "receive" ->
            case f.receive_window || f.due_on do
              nil -> entry.title <> " needs someone to receive it."
              when_due -> "#{entry.title} is due #{when_due}. Can you receive it?"
            end

          "dispatch" ->
            "Follow up with the shop about #{entry.title}."

          "pickup" ->
            "#{entry.title} by #{f.due_on}."

          "refund" ->
            "Check whether the refund arrived for #{f.title}."
        end

      %{
        id: notice.id,
        title: "Parcelio",
        body: body,
        url: "/",
        tag: "parcelio-reminder-#{notice.id}"
      }
    else
      _ -> nil
    end
  end

  def feed(scope, nil) do
    %{
      cursor:
        Repo.one(from n in FollowUpNotice, where: n.user_id == ^scope.user.id, select: max(n.id)) ||
          0,
      alerts: []
    }
  end

  def feed(scope, after_id) do
    ids =
      Repo.all(
        from n in FollowUpNotice,
          where: n.user_id == ^scope.user.id and n.id > ^after_id,
          order_by: n.id,
          limit: 100,
          select: n.id
      )

    %{
      cursor: List.last(ids) || after_id,
      alerts: Enum.flat_map(ids, &List.wrap(message(scope, &1)))
    }
  end

  defp deliver(job, now) do
    job = Repo.preload(job, [:notice, :subscription])

    with %{user_id: user_id} = notice <- job.notice,
         %{user_id: ^user_id} = sub <- job.subscription,
         %User{status: :active} = user <- Repo.get(User, user_id),
         %{} = payload <- message(Scope.for_user(user), notice.id),
         :retry <- Notifications.send_reminder(Scope.for_user(user), sub, payload),
         true <- job.attempts < 5 do
      Repo.update(
        change(job,
          attempts: job.attempts + 1,
          next_attempt_at: DateTime.add(now, 60 * (job.attempts + 1))
        )
      )
    else
      _ -> Repo.delete_all(from d in FollowUpDelivery, where: d.id == ^job.id)
    end
  end
end
