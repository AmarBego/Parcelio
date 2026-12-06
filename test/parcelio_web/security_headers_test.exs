defmodule ParcelioWeb.SecurityHeadersTest do
  use ParcelioWeb.ConnCase

  test "browser responses enforce the application content security policy", %{conn: conn} do
    response = get(conn, ~p"/users/log-in")
    assert [policy] = get_resp_header(response, "content-security-policy")
    assert policy =~ "default-src 'self'"
    assert policy =~ "script-src 'self'"
    assert policy =~ "object-src 'none'"
    assert policy =~ "frame-ancestors 'none'"
    assert policy =~ "frame-src 'none'"
    assert policy =~ "form-action 'self'"
  end
end
