defmodule ParcelioWeb.TrustedProxy.PeersTest do
  use ExUnit.Case, async: true

  alias ParcelioWeb.TrustedProxy.{DockerDNS, Peers}

  test "refresh replaces connector addresses and drops unavailable services" do
    old = {172, 23, 0, 2}
    new = {172, 23, 0, 4}
    dns = start_supervised!({Agent, fn -> [old] end})
    resolve = fn ["cloudflared"] -> Agent.get(dns, & &1) end

    pid =
      start_supervised!(
        {Peers, name: __MODULE__, entries: "::ffff:127.0.0.1, CLOUDFLARED", resolve: resolve}
      )

    assert Peers.addresses(__MODULE__) == [{127, 0, 0, 1}, old]

    for addresses <- [[new], []] do
      Agent.update(dns, fn _ -> addresses end)
      send(pid, :refresh)
      :sys.get_state(pid)
      assert Peers.addresses(__MODULE__) == [{127, 0, 0, 1} | addresses]
    end
  end

  test "explicit numeric and empty lists do not discover services" do
    resolve = fn _ -> flunk("unexpected Docker DNS lookup") end

    for {name, entries, expected} <- [
          {:parcelio_explicit_peers_test, "192.0.2.8", [{192, 0, 2, 8}]},
          {:parcelio_empty_peers_test, "", []}
        ] do
      child =
        Supervisor.child_spec({Peers, name: name, entries: entries, resolve: resolve}, id: name)

      start_supervised!(child)
      assert Peers.addresses(name) == expected
    end
  end

  test "rejects public DNS names and malformed addresses in the proxy list" do
    for entry <- ["example.com", "10.0.0.0/8", "172.16.0.999", "https://proxy", "*"] do
      assert {:error, {{%ArgumentError{}, _stack}, _child}} =
               start_supervised({Peers, name: :parcelio_invalid_peers_test, entries: entry})
    end
  end

  test "discovered addresses must belong to the same private network and address family" do
    local = {172, 23, 0, 4}
    mask = {255, 255, 0, 0}
    assert DockerDNS.on_link?({172, 23, 0, 11}, local, mask)
    refute DockerDNS.on_link?({172, 24, 0, 11}, local, mask)
    refute DockerDNS.on_link?({127, 0, 0, 1}, local, mask)
    refute DockerDNS.on_link?({203, 0, 113, 1}, {203, 0, 113, 2}, mask)

    local6 = {0xFD01, 2, 3, 4, 0, 0, 0, 1}
    mask6 = {65535, 65535, 65535, 65535, 0, 0, 0, 0}
    assert DockerDNS.on_link?({0xFD01, 2, 3, 4, 0, 0, 0, 5}, local6, mask6)
    refute DockerDNS.on_link?({0xFD01, 2, 3, 5, 0, 0, 0, 5}, local6, mask6)
    refute DockerDNS.on_link?(local, local6, mask6)
  end
end
