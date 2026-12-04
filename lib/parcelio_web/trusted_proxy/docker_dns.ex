defmodule ParcelioWeb.TrustedProxy.DockerDNS do
  @moduledoc false
  import Bitwise, only: [band: 2]

  @dns [
    nameservers: [{{127, 0, 0, 11}, 53}],
    alt_nameservers: [],
    recurse: false,
    retry: 1,
    timeout: 500
  ]

  def addresses(services) do
    with {:ok, interfaces} <- :net.getifaddrs() do
      networks =
        for %{flags: flags, addr: %{addr: ip, family: family}, netmask: %{addr: mask}} <-
              interfaces,
            :up in flags and :loopback not in flags and private?(ip),
            do: {ip, mask, if(family == :inet, do: :a, else: :aaaa)}

      for {local, mask, type} <- networks,
          service <- services,
          name <- service_names(service, local, length(networks) > 1),
          ip <- lookup(name, type),
          on_link?(ip, local, mask),
          do: ip
    else
      _ -> []
    end
  end

  # An absolute service name works even if the Compose network has a name
  # too long for a DNS label. On multihomed containers also ask for each
  # network's alias, since Docker can return just one network for a bare name.
  defp service_names(service, _local, false), do: [String.to_charlist(service <> ".")]

  defp service_names(service, local, true) do
    name = String.to_charlist(service <> ".")

    scoped =
      for ptr <- lookup(local, :ptr),
          [_host, network] <- [:string.split(ptr, ~c".")],
          do: name ++ network ++ ~c"."

    [name | scoped]
  end

  defp lookup(name, type), do: :inet_res.lookup(name, :in, type, @dns, 600)

  def on_link?(ip, local, mask) do
    private?(ip) and tuple_size(ip) == tuple_size(local) and
      Enum.all?(0..(tuple_size(ip) - 1), fn index ->
        bits = elem(mask, index)
        band(elem(ip, index), bits) == band(elem(local, index), bits)
      end)
  end

  defp private?({10, _, _, _}), do: true
  defp private?({172, second, _, _}) when second in 16..31, do: true
  defp private?({192, 168, _, _}), do: true
  defp private?({first, _, _, _, _, _, _, _}) when first in 0xFC00..0xFDFF, do: true
  defp private?(_ip), do: false
end
