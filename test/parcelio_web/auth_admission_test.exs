defmodule ParcelioWeb.AuthAdmissionTest do
  use ParcelioWeb.ConnCase, async: true
  alias ParcelioWeb.AuthAdmission

  test "the router assigns an admission budget to each credential flow" do
    for {method, path, budget} <- [
          {:post, "/users/log-in", :signin},
          {:post, "/auth/oidc", :provider},
          {:get, "/auth/oidc/callback", :provider},
          {:post, "/api/v1/session/exchange", :exchange},
          {:post, "/household/accept/recovery", :recovery},
          {:post, "/mobile/authorize", :confirmation}
        ] do
      conn = Phoenix.ConnTest.dispatch(build_conn(), @endpoint, method, path)
      assert conn.private.auth_admission == budget
    end
  end

  test "caps concurrent work, isolates recovery, and normalizes account attempts" do
    server = start_supervised!({AuthAdmission, name: :admission_test, scale: 1})
    ip = {192, 0, 2, 1}

    slots =
      for id <- 1..3 do
        assert {:ok, ref} = AuthAdmission.checkout(:signin, ip, "user#{id}@example.test", server)
        ref
      end

    assert :limited = AuthAdmission.checkout(:signin, ip, nil, server)
    assert {:ok, recovery} = AuthAdmission.checkout(:recovery, ip, nil, server)
    Enum.each([recovery | slots], &AuthAdmission.release(&1, server))

    for _ <- 1..5 do
      {:ok, ref} = AuthAdmission.checkout(:signin, ip, "new@example.test", server)
      AuthAdmission.release(ref, server)
    end

    assert :limited = AuthAdmission.checkout(:signin, ip, " NEW@example.test ", server)
    assert {:ok, _} = AuthAdmission.checkout(:signin, ip, "other@example.test", server)
  end
end
