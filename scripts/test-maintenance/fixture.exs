alias Parcelio.{Accounts, DeliveryIntelligence, Maintenance, Repo, Tracking}
alias Parcelio.Accounts.{Household, Scope, User, UserToken}
alias Parcelio.DeliveryIntelligence.{Assessment, Job, Settings, SharedProvider, Usage}
alias Parcelio.Notifications.{Delivery, Notification, Subscription}
alias Parcelio.Tracking.{Event, Follow, Parcel, Snapshot}

password = "Fixture password only for test"
key = "sk-fictional-release-test-only"
now = DateTime.utc_now(:second)
later = DateTime.add(now, 14, :day)

endpoint = ParcelioWeb.Endpoint
endpoint_config = Application.fetch_env!(:parcelio, endpoint)
{:ok, _} = Phoenix.Config.start_link({endpoint, endpoint_config, [], []})

{:ok, _, _} =
  Ecto.Migrator.with_repo(Repo, fn repo ->
    case System.argv() do
      ["pre_upgrade"] ->
        [_latest | earlier] = Enum.reverse(Parcelio.Maintenance.Database.known_migrations())
        [_ | _] = Ecto.Migrator.run(repo, :up, to: hd(earlier), log: false)

      ["seed"] ->
        for {name, role} <- [{"admin", :administrator}, {"owner", :member}, {"reader", :member}] do
          %User{role: role}
          |> User.registration_changeset(%{
            display_name: name,
            email: name <> "@example.test",
            password: password,
            password_confirmation: password
          })
          |> repo.insert!()
        end

        admin = Accounts.get_user_by_email("admin@example.test")
        owner = Accounts.get_user_by_email("owner@example.test")
        reader = Accounts.get_user_by_email("reader@example.test")
        _ = Accounts.generate_user_session_token(admin)

        repo.update!(Ecto.Changeset.change(owner, notification_preferences: %{"events" => true}))

        for {tracking, visibility} <- [{"DEMO-PRIVATE", :private}, {"DEMO-SHARED", :household}] do
          %Parcel{user_id: owner.id, next_refresh_at: later, last_synced_at: now}
          |> Parcel.changeset(%{tracking_number: tracking, visibility: visibility})
          |> repo.insert!()
        end

        parcel = repo.get_by!(Parcel, tracking_number: "DEMO-SHARED")
        repo.insert!(%Follow{user_id: reader.id, parcel_id: parcel.id})

        repo.insert!(%Event{
          parcel_id: parcel.id,
          fingerprint: "test-scan",
          data: %{},
          stage: "accepted"
        })

        snapshot =
          repo.insert!(%Snapshot{
            parcel_id: parcel.id,
            response: %{},
            successful: true,
            http_status: 200
          })

        assessment =
          repo.insert!(%Assessment{
            parcel_id: parcel.id,
            snapshot_id: snapshot.id,
            trigger: "manual",
            source: "local",
            verdict: "uncertain",
            summary: "The fictional estimate is uncertain.",
            explanation: "A new scan may help.",
            reason_codes: %{"values" => ["missing_information"]},
            context: %{},
            context_hash: "test-facts",
            period: "test-period",
            version: "test-v1"
          })

        subscription =
          repo.insert!(%Subscription{
            user_id: reader.id,
            endpoint: "https://push.example.test/demo",
            p256dh: "fixture-public",
            auth: "fixture-auth",
            label: "Fixture device"
          })

        notice =
          repo.insert!(%Notification{
            user_id: reader.id,
            parcel_id: parcel.id,
            snapshot_id: snapshot.id,
            assessment_id: assessment.id,
            kinds: %{"values" => ["events"]}
          })

        repo.insert!(%Delivery{notification_id: notice.id, subscription_id: subscription.id})
        repo.insert!(%Job{parcel_id: parcel.id, run_at: later, manual_at: now})

        {:ok, encrypted} = Settings.seal(0, key)
        provider = SharedProvider.get()

        repo.insert!(struct!(provider, %{provider_selected: true, key_ciphertext: encrypted}))

        repo.insert!(%Settings{
          user_id: owner.id,
          consent: true,
          consent_target: Settings.target(provider)
        })

        repo.insert!(%Usage{
          user_id: owner.id,
          kind: "assessment",
          model: "test",
          effort: "low",
          pricing: %{},
          reserved_nanos: 10
        })

        {:ok, _} = Maintenance.update_preferences(Scope.for_user(admin), %{daily: 5})

      ["verify-restored"] ->
        %User{role: :administrator} =
          admin =
          Accounts.get_user_by_email_and_password("admin@example.test", password)

        %User{role: :member} =
          owner =
          Accounts.get_user_by_email_and_password("owner@example.test", password)

        %User{role: :member} =
          reader =
          Accounts.get_user_by_email_and_password("reader@example.test", password)

        private = repo.get_by!(Parcel, tracking_number: "DEMO-PRIVATE")
        shared = repo.get_by!(Parcel, tracking_number: "DEMO-SHARED")
        nil = Tracking.get(Scope.for_user(admin), private.id)
        nil = Tracking.get(Scope.for_user(reader), private.id)
        %Parcel{visibility: :private} = Tracking.get(Scope.for_user(owner), private.id)
        %Parcel{visibility: :household} = Tracking.get(Scope.for_user(reader), shared.id)
        %Follow{} = Tracking.following(Scope.for_user(reader), shared)
        true = owner.notification_preferences["events"]
        {:error, :initialized} = Household.issue_setup()
        %Assessment{verdict: "uncertain"} = DeliveryIntelligence.latest(shared.id)
        {:ok, ^key} = Settings.open(DeliveryIntelligence.configuration(owner.id))
        true = DeliveryIntelligence.configuration(owner.id).consent
        1 = repo.aggregate(Usage, :count)
        1 = repo.aggregate(Event, :count)
        1 = repo.aggregate(Snapshot, :count)
        1 = repo.aggregate(Subscription, :count)
        1 = repo.aggregate(Notification, :count)
        0 = repo.aggregate(UserToken, :count)
        0 = repo.aggregate(Job, :count)
        0 = repo.aggregate(Delivery, :count)
        5 = Maintenance.preferences().daily

        IO.puts(
          "Restored household, authorization, tracking history, credentials and queues verified"
        )
    end
  end)
