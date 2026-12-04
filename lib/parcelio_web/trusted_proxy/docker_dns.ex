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

  # Docker's PTR records identify the network of each interface. Qualifying the
  # service by that network also works when containers share multiple networks.
  def addresses(services) do
    with {:ok, interfaces} <- :net.getifaddrs() do
      for %{flags: flags, addr: %{addr: local, family: family}, netmask: %{addr: mask}} <-
            interfaces,
          :up in flags and :loopback not in flags and private?(local),
          ptr <- lookup(local, :ptr),
          [_host, network] <- [:string.split(ptr, ~c".")],
          service <- services,
          name = String.to_charlist(service) ++ ~c"." ++ network ++ ~c".",
          ip <- lookup(name, if(family == :inet, do: :a, else: :aaaa)),
          on_link?(ip, local, mask),
          do: ip
    else
      _ -> []
    end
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
