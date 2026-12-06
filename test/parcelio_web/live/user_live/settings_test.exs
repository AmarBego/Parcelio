defmodule ParcelioWeb.UserLive.SettingsTest do
  use ParcelioWeb.ConnCase
  import Phoenix.LiveViewTest
  alias ParcelioWeb.DeliveryCredentialController

  test "the account editor saves a name and the Android pairing row offers both connection methods",
       context do
    %{conn: conn} = register_and_log_in_user(context)
    {:ok, account, _} = live(conn, ~p"/settings/account")
    account |> form("#account-display-name", profile: %{display_name: "Alex"}) |> render_submit()
    assert has_element?(account, "#account-information .settings-profile strong", "Alex")

    {:ok, devices, _} = live(conn, ~p"/settings/devices")
    assert has_element?(devices, "#connect-my-phone img[src='/settings/devices/android/qr']")

    assert has_element?(
             devices,
             "#connect-my-phone #open-android-app[href^='io.github.amarbego.parcelio:/connect?']"
           )

    assert has_element?(devices, "#android-pairing #manage-android-sessions")
  end

  test "settings and their deep links require authentication", %{conn: conn} do
    for path <- [
          ~p"/settings",
          ~p"/settings/delivery-intelligence/connection"
        ] do
      assert {:error, {:redirect, %{to: "/users/log-in"}}} = live(conn, path)
    end
  end

  test "the settings overview links to focused pages", context do
    %{conn: conn} = register_and_log_in_user(context)
    {:ok, view, _html} = live(conn, ~p"/settings")

    assert has_element?(
             view,
             "#settings-account-group #settings-overview-devices[href='/settings/devices']"
           )

    assert has_element?(
             view,
             "#settings-account-group #settings-overview-account[href='/settings/account']"
           )

    assert has_element?(view, "#settings-preferences-group #settings-overview-notifications")
    assert has_element?(view, "#settings-household-group #settings-overview-tracking")
    assert has_element?(view, "#settings-overview-tracking .settings-description")
    refute has_element?(view, "#password-form")
    refute has_element?(view, "#delivery-api-key")

    view |> element("#settings-overview-account") |> render_click()
    assert_patch(view, ~p"/settings/account")
    refute has_element?(view, "#password-form")

    view |> element("#change-password") |> render_click()
    assert_patch(view, ~p"/settings/account/password")
    assert has_element?(view, "#password-form")

    view |> element("#settings-back") |> render_click()
    assert_patch(view, ~p"/settings/account")
    view |> element("#settings-back") |> render_click()
    assert_patch(view, ~p"/settings")
  end

  test "the directory shows an accent saved in the same settings session", context do
    %{conn: conn} = register_and_log_in_user(context)
    {:ok, view, _} = live(conn, ~p"/settings/appearance")
    render_hook(view, "save-accent", %{"color" => "#6954cd"})
    view |> element("#settings-back") |> render_click()
    assert has_element?(view, "#settings-overview-appearance .settings-link-value", "Iris")
  end

  test "members see their personal settings and household directory", %{conn: conn} do
    member = Parcelio.AccountsFixtures.user_fixture(%{role: :member})
    {:ok, view, _} = conn |> log_in_user(member) |> live(~p"/settings")

    assert has_element?(view, "#settings-preferences-group #settings-overview-intelligence")
    assert has_element?(view, "#settings-household-group #settings-overview-household")
    refute has_element?(view, "#settings-overview-tracking")
    refute has_element?(view, "#settings-overview-maintenance")
  end

  test "settings save account notification preferences", context do
    %{conn: conn, user: user} = register_and_log_in_user(context)
    {:ok, view, _html} = live(conn, ~p"/settings/notifications")

    for {_label, key} <- Parcelio.Notifications.kinds() do
      assert has_element?(view, "#account-preferences #preferences-#{key}[role=switch]")
    end

    view
    |> form("#account-preferences", %{"preferences" => %{"delivered" => "true"}})
    |> render_submit()

    updated = Parcelio.Accounts.get_user_by_email(user.email)
    assert updated.notification_preferences["delivered"]
    refute updated.notification_preferences["events"]
  end

  test "a previously registered browser can be identified and removed while Web Push is off",
       context do
    %{conn: conn, scope: scope} = register_and_log_in_user(context)
    vapid = Application.get_env(:web_push_ex, :vapid, [])
    Application.put_env(:web_push_ex, :vapid, [])
    on_exit(fn -> Application.put_env(:web_push_ex, :vapid, vapid) end)

    {key, _private} = :crypto.generate_key(:ecdh, :prime256v1)
    endpoint = "https://fcm.googleapis.com/fcm/send/settings-browser"

    {:ok, device} =
      Parcelio.Notifications.register_device(scope, %{
        "endpoint" => endpoint,
        "keys" => %{
          "p256dh" => Base.url_encode64(key, padding: false),
          "auth" => Base.url_encode64(:crypto.strong_rand_bytes(16), padding: false)
        }
      })

    {:ok, view, _} = live(conn, ~p"/settings/devices")
    assert has_element?(view, "#push-server-unavailable")
    view |> element("#push-device") |> render_hook("identify-device", %{endpoint: endpoint})
    assert has_element?(view, "#devices-#{device.id}", "This browser")
    view |> element("#remove-devices-#{device.id}") |> render_click()
    assert has_element?(view, "#empty-push-devices")
  end

  test "tracking defaults to Adaptive and persists Fixed when saved", context do
    %{conn: conn, user: user} = register_and_log_in_user(context)
    {:ok, view, _html} = live(conn, ~p"/settings/tracking")
    assert has_element?(view, "#polling_mode-adaptive[checked]")
    assert has_element?(view, "#tracking-save[disabled]")
    refute has_element?(view, "#fixed-tracking-interval")

    edit = form(view, "#polling-settings", %{"polling" => %{"mode" => "fixed"}})
    render_change(edit)
    assert has_element?(view, "#fixed-tracking-interval")
    assert Parcelio.Accounts.get_user_by_email(user.email).polling_mode == :adaptive

    render_submit(edit)
    assert Parcelio.Tracking.Schedule.mode(user) == :fixed
    assert has_element?(view, "#polling_mode-fixed[checked]")
  end

  test "delivery intelligence keeps hidden settings when changing mode", context do
    %{conn: conn, scope: scope} = register_and_log_in_user(context)
    {:ok, view, _html} = live(conn, ~p"/settings/delivery-intelligence")
    assert has_element?(view, "#intelligence_mode-disabled[checked]")
    refute has_element?(view, "#assessment-schedule")

    view
    |> form("#delivery-intelligence-settings", %{"intelligence" => %{"mode" => "local"}})
    |> render_change()

    assert has_element?(view, "#assessment-schedule")
    assert has_element?(view, "#assessment-provider")

    view
    |> form("#delivery-intelligence-settings", %{
      "intelligence" => %{
        "mode" => "local",
        "morning_time" => "08:15",
        "evening_enabled" => "false"
      }
    })
    |> render_submit()

    view
    |> form("#delivery-intelligence-settings", %{"intelligence" => %{"mode" => "disabled"}})
    |> render_submit()

    assert %{config: %{mode: :disabled, morning_time: ~T[08:15:00], evening_enabled: false}} =
             Parcelio.DeliveryIntelligence.settings(scope)

    refute has_element?(view, "#delivery-api-key")
  end

  test "AI-assisted settings require explicit consent and withdrawal switches to Local",
       context do
    %{conn: conn, scope: scope} = register_and_log_in_user(context)
    assert {:ok, _} = Parcelio.DeliveryIntelligence.save_key(scope, "sk-test-configuration-key")
    {:ok, view, _html} = live(conn, ~p"/settings/delivery-intelligence")

    view
    |> form("#delivery-intelligence-settings", %{"intelligence" => %{"mode" => "ai"}})
    |> render_change()

    assert has_element?(view, "#intelligence_consent:not([checked])")
    assert has_element?(view, "#active-assessment-mode strong", "Disabled")

    view
    |> form("#delivery-intelligence-settings", %{
      "intelligence" => %{"mode" => "ai", "consent" => "false"}
    })
    |> render_submit()

    assert has_element?(view, "#intelligence_consent-errors")

    assert %{config: %{mode: :disabled, consent: false}} =
             Parcelio.DeliveryIntelligence.settings(scope)

    view
    |> form("#delivery-intelligence-settings", %{
      "intelligence" => %{"mode" => "ai", "consent" => "true"}
    })
    |> render_submit()

    assert %{config: %{mode: :ai, consent: true}} = Parcelio.DeliveryIntelligence.settings(scope)

    view |> element("#assessment-privacy") |> render_click()
    assert_patch(view, ~p"/settings/delivery-intelligence/privacy")
    view |> element("#withdraw-intelligence-consent") |> render_click()

    assert %{config: %{mode: :local, consent: false}} =
             Parcelio.DeliveryIntelligence.settings(scope)
  end

  test "privacy shows a collapsed metadata example with fictional data", context do
    %{conn: conn, scope: scope} = register_and_log_in_user(context)

    {:ok, parcel} =
      Parcelio.Tracking.create(scope, %{
        tracking_number: "PRIVATE54321",
        name: "My private shipment"
      })

    {:ok, view, _html} = live(conn, ~p"/settings/delivery-intelligence/privacy")
    assert has_element?(view, "#example-metadata:not([open]) > summary", "Example metadata sent")
    assert has_element?(view, "#example-metadata-json", ~s("recent_events"))
    assert has_element?(view, "#example-metadata-json", ~s("customs_pending": null))
    refute has_element?(view, "#example-metadata-json", parcel.tracking_number)
    refute has_element?(view, "#example-metadata-json", parcel.name)
  end

  test "provider settings render their own consent and keep the fictional metadata example",
       context do
    %{conn: conn, scope: scope} = register_and_log_in_user(context)
    {:ok, view, _html} = live(conn, ~p"/settings/delivery-intelligence/connection")

    assert has_element?(view, "#connection_provider option[value='']", "Select a provider")
    refute has_element?(view, "#connection_provider option:not([value=''])[selected]")
    refute has_element?(view, "#provider-api-key")
    refute has_element?(view, "#provider-status")

    provider_form =
      form(view, "#assessment-provider-form", %{"connection" => %{"provider" => "claude"}})

    render_change(provider_form)
    assert has_element?(view, "#delivery-api-key")
    refute has_element?(view, "#test-delivery-connection")
    refute Parcelio.DeliveryIntelligence.settings(scope).config.provider_selected
    render_submit(provider_form)

    assert %{config: %{provider: :claude, consent: false, claude_consent: false}} =
             Parcelio.DeliveryIntelligence.settings(scope)

    render_patch(view, ~p"/settings/delivery-intelligence")

    editor = form(view, "#delivery-intelligence-settings", %{"intelligence" => %{"mode" => "ai"}})
    render_change(editor)
    assert has_element?(view, "#intelligence_claude_consent:not([checked])")

    render_patch(view, ~p"/settings/delivery-intelligence/connection")

    view
    |> form("#assessment-provider-form", %{"connection" => %{"provider" => "compatible"}})
    |> render_change()

    assert has_element?(view, "#connection_compatible_url")
    assert has_element?(view, "#provider-api-key #delivery-api-key")

    view
    |> form("#assessment-provider-form", %{
      "connection" => %{
        "provider" => "compatible",
        "compatible_url" => "http://localhost:11434/v1",
        "model" => "local/example"
      }
    })
    |> render_submit()

    assert has_element?(view, "#test-delivery-connection")
    render_patch(view, ~p"/settings/delivery-intelligence/privacy")
    assert has_element?(view, "#external-privacy", "Parcelio cannot verify who processes")
    assert has_element?(view, "#manage-consent", "Sharing off")
    assert has_element?(view, "#example-metadata:not([open])")
  end

  test "the connection page keeps the sealed API key form visible", context do
    %{conn: conn, scope: scope} = register_and_log_in_user(context)
    assert {:ok, _} = Parcelio.DeliveryIntelligence.save_key(scope, "sk-test-redacted-credential")
    {:ok, view, _html} = live(conn, ~p"/settings/delivery-intelligence/connection")

    refute has_element?(view, "#provider-api-key details")
    assert has_element?(view, "#provider-api-key-label", "API key")
    assert has_element?(view, "#provider-test-description", "Saving a key runs a test")
    assert has_element?(view, "#delivery-api-key[type=password][name='']")
    assert has_element?(view, "input[type=hidden][name='credential[sealed_key]']")
  end

  test "saving a key activates the selected provider and automatically tests it", context do
    %{conn: conn, scope: scope} = register_and_log_in_user(context)
    alias Parcelio.DeliveryIntelligence
    alias Parcelio.DeliveryIntelligence.{Settings, Work}

    config = DeliveryIntelligence.configuration(scope.user.id)
    origin = Settings.target(config)
    target = Settings.target(%{config | provider: :claude})
    key = "sk-ant-synthetic-for-connection-test"
    sealed = seal_key(key, DeliveryCredentialController.form_label(scope, target))

    previous = Req.default_options()
    Req.default_options(plug: {Req.Test, __MODULE__})
    on_exit(fn -> Req.default_options(previous) end)

    Req.Test.expect(__MODULE__, fn conn ->
      assert conn.host == "api.anthropic.com"
      assert Plug.Conn.get_req_header(conn, "x-api-key") == [key]
      assert [%{"content" => context}] = conn.body_params["messages"]
      assert Jason.decode!(context)["carrier"] == "Example Carrier"

      Req.Test.json(conn, %{
        "stop_reason" => "end_turn",
        "content" => [
          %{
            "type" => "text",
            "text" =>
              Jason.encode!(%{
                "verdict" => "estimate_missed",
                "reason_codes" => ["deadline_passed"],
                "summary" => "The delivery estimate has passed.",
                "explanation" => "Tracking has yet to record delivery."
              })
          }
        ]
      })
    end)

    saved =
      conn
      |> put_req_header("x-requested-with", "XMLHttpRequest")
      |> post(~p"/users/delivery-intelligence/key", %{
        "credential" => %{"provider" => "claude", "origin" => origin, "sealed_key" => sealed}
      })

    assert json_response(saved, 200) == %{
             "message" => "Claude API key saved. Connection test queued."
           }

    assert %{
             test_pending?: true,
             config: %{
               provider: :claude,
               provider_selected: true,
               mode: :disabled,
               claude_consent: false
             }
           } = DeliveryIntelligence.settings(scope)

    assert :worked = Work.run_next()
    assert %{tested?: true, test_pending?: false} = DeliveryIntelligence.settings(scope)

    {:ok, view, _} = live(conn, ~p"/settings/delivery-intelligence/connection")
    assert has_element?(view, "#delivery-connection-status", "Connection verified")
    assert has_element?(view, "#test-delivery-connection:not([disabled])")
    view |> element("#test-delivery-connection") |> render_click()
    assert DeliveryIntelligence.settings(scope).test_pending?
  end

  test "a new compatible endpoint and its sealed key are saved together", context do
    %{conn: conn, scope: scope} = register_and_log_in_user(context)
    alias Parcelio.DeliveryIntelligence
    alias Parcelio.DeliveryIntelligence.Settings

    config = DeliveryIntelligence.configuration(scope.user.id)

    attrs = %{
      "provider" => "compatible",
      "compatible_url" => "http://localhost:11434/v1/",
      "model" => "local/example"
    }

    draft = Ecto.Changeset.apply_action!(Settings.connection_changeset(config, attrs), :validate)
    key = "synthetic-compatible-key"
    sealed = seal_key(key, DeliveryCredentialController.form_label(scope, Settings.target(draft)))
    credential = Map.merge(attrs, %{"origin" => Settings.target(config), "sealed_key" => sealed})

    saved = post(conn, ~p"/users/delivery-intelligence/key", %{"credential" => credential})
    assert redirected_to(saved) == ~p"/settings/delivery-intelligence/connection"

    assert %{provider_selected: true, provider: :compatible} =
             updated = DeliveryIntelligence.configuration(scope.user.id)

    assert updated.compatible_url == "http://localhost:11434/v1"
    assert updated.model == "local/example"
    assert {:ok, ^key} = Settings.open(updated)
    assert DeliveryIntelligence.settings(scope).test_pending?
  end

  test "background key saves return validation errors on the connection page", context do
    %{conn: conn, scope: scope} = register_and_log_in_user(context)

    invalid =
      conn
      |> put_req_header("x-requested-with", "XMLHttpRequest")
      |> post(~p"/users/delivery-intelligence/key", %{"credential" => %{"sealed_key" => ""}})

    assert json_response(invalid, 422) == %{
             "message" => Parcelio.DeliveryIntelligence.message(:invalid_key_format)
           }

    refute Parcelio.DeliveryIntelligence.settings(scope).key_configured?
  end

  test "credential form posts are scoped and omit plaintext from router telemetry", context do
    %{conn: conn, scope: scope} = register_and_log_in_user(context)
    key = "sk-unique-test-plaintext-key"
    ref = make_ref()

    :ok =
      :telemetry.attach(
        ref,
        [:phoenix, :router_dispatch, :start],
        &__MODULE__.capture_form_params/4,
        self()
      )

    on_exit(fn -> :telemetry.detach(ref) end)

    sealed = seal_key(key, DeliveryCredentialController.form_label(scope))
    body = Plug.Conn.Query.encode(%{"credential" => %{"sealed_key" => sealed}})

    signed_out =
      post(
        put_req_header(build_conn(), "content-type", "application/x-www-form-urlencoded"),
        ~p"/users/delivery-intelligence/key",
        body
      )

    assert redirected_to(signed_out) == ~p"/users/log-in"
    assert_receive {:credential_params, params}
    refute inspect(params) =~ key
    refute Parcelio.DeliveryIntelligence.settings(scope).key_configured?

    other = register_and_log_in_user(%{conn: build_conn()})
    replay = put_req_header(other.conn, "content-type", "application/x-www-form-urlencoded")

    assert redirected_to(post(replay, ~p"/users/delivery-intelligence/key", body)) ==
             ~p"/settings/delivery-intelligence/connection"

    assert_receive {:credential_params, _}
    refute Parcelio.DeliveryIntelligence.settings(other.scope).key_configured?

    saved = conn |> put_req_header("content-type", "application/x-www-form-urlencoded")
    saved = post(saved, ~p"/users/delivery-intelligence/key", body)
    assert redirected_to(saved) == ~p"/settings/delivery-intelligence/connection"
    assert_receive {:credential_params, params}
    refute inspect(params) =~ key
    assert Parcelio.DeliveryIntelligence.settings(scope).key_configured?

    assert Phoenix.Flash.get(saved.assigns.flash, :info) ==
             "OpenAI API key saved. Connection test queued."

    removed =
      build_conn()
      |> log_in_user(scope.user)
      |> put_req_header("content-type", "application/x-www-form-urlencoded")

    removed = post(removed, ~p"/users/delivery-intelligence/key", "_method=delete")
    assert redirected_to(removed) == ~p"/settings/delivery-intelligence/connection"
    refute Parcelio.DeliveryIntelligence.settings(scope).key_configured?
    refute Parcelio.DeliveryIntelligence.settings(scope).config.provider_selected

    {:ok, view, _} = live(conn, ~p"/settings/delivery-intelligence/connection")
    refute has_element?(view, "#connection_provider option:not([value=''])[selected]")
    refute has_element?(view, "#provider-api-key")
    refute has_element?(view, "#provider-status")
    render_patch(view, ~p"/settings/delivery-intelligence")
    assert has_element?(view, "#delivery-connection-status", "No provider selected")
  end

  def capture_form_params(_, _, %{conn: conn}, pid) do
    send(pid, {:credential_params, conn.params})
  end

  defp seal_key(key, label) do
    public = Base.decode64!(DeliveryCredentialController.form_public_key())
    public = :public_key.pem_entry_decode({:SubjectPublicKeyInfo, public, :not_encrypted})

    :public_key.encrypt_public(key, public,
      rsa_padding: :rsa_pkcs1_oaep_padding,
      rsa_oaep_md: :sha256,
      rsa_mgf1_md: :sha256,
      rsa_oaep_label: label
    )
    |> Base.encode64()
  end
end
