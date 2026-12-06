defmodule Parcelio.Accounts.Access do
  @moduledoc "Verifies and links a household member's Cloudflare Access application identity."
  use GenServer
  import Ecto.Changeset
  alias Parcelio.{Accounts, Repo}
  alias Parcelio.Accounts.{Scope, SignInPolicy, User}

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)
  @impl true
  def init(_), do: {:ok, nil}

  def configuration do
    with {team, aud} when is_binary(team) and is_binary(aud) <-
           Application.get_env(:parcelio, :access_identity),
         true <- Regex.match?(~r/\A[a-z0-9][a-z0-9-]{0,62}\.cloudflareaccess\.com\z/, team),
         true <- Regex.match?(~r/\A[a-fA-F0-9]{64}\z/, aud) do
      {"https://" <> team, aud}
    else
      _ -> nil
    end
  end

  def verify([token]) when is_binary(token) and byte_size(token) <= 16384 do
    with {issuer, aud} <- configuration(),
         [encoded, _, _] <- String.split(token, ".", parts: 3),
         {:ok, header} <- Base.url_decode64(encoded, padding: false),
         {:ok, %{"alg" => "RS256", "kid" => kid}}
         when is_binary(kid) and byte_size(kid) in 1..255 <- Jason.decode(header),
         %{} = key <- signing_key(issuer, kid) do
      verify_signature(token, key, issuer, aud, System.system_time(:second))
    else
      _ -> :error
    end
  catch
    :exit, _ -> :error
  end

  def verify(_), do: :error

  def verify_signature(token, key, issuer, aud, now) do
    with {true,
          %JOSE.JWT{
            fields:
              %{
                "type" => "app",
                "iss" => ^issuer,
                "sub" => sub,
                "aud" => audiences,
                "email" => email,
                "exp" => expires,
                "iat" => issued
              } = claims
          }, _} <-
           JOSE.JWT.verify_strict(JOSE.JWK.from_map(key), ["RS256"], token),
         true <- is_binary(sub) and byte_size(sub) in 1..255 and is_binary(email) and email != "",
         true <-
           is_list(audiences) and aud in audiences and not Map.has_key?(claims, "common_name"),
         true <- is_integer(expires) and is_integer(issued) and issued <= now and now < expires,
         true <-
           is_integer(Map.get(claims, "nbf", issued)) and Map.get(claims, "nbf", issued) <= now do
      {:ok, {issuer, sub}}
    else
      _ -> :error
    end
  rescue
    _ -> :error
  end

  @impl true
  def handle_call({:keys, issuer, force?}, _from, cache) do
    now = System.monotonic_time(:second)

    case cache do
      %{issuer: ^issuer, expires_at: until, refresh_after: refresh_after, result: result}
      when until > now and (not force? or refresh_after > now) ->
        {:reply, result, cache}

      _ ->
        result = load_keys(issuer)

        case {force?, result, cache} do
          {true, :error,
           %{
             issuer: ^issuer,
             expires_at: expires_at,
             result: {:ok, [_ | _]} = last_known_good
           } = current}
          when expires_at > now ->
            next = %{current | refresh_after: now + 30}
            {:reply, last_known_good, next}

          _ ->
            ttl = if result == :error, do: 30, else: 600
            refresh_after = if force? or result == :error, do: now + 30, else: now

            next = %{
              issuer: issuer,
              expires_at: now + ttl,
              refresh_after: refresh_after,
              result: result
            }

            {:reply, result, next}
        end
    end
  end

  defp signing_key(issuer, kid) do
    with {:ok, keys} <- GenServer.call(__MODULE__, {:keys, issuer, false}, 10_000) do
      case Enum.find(keys, &(&1["kid"] == kid)) do
        nil ->
          with {:ok, refreshed} <- GenServer.call(__MODULE__, {:keys, issuer, true}, 10_000) do
            Enum.find(refreshed, &(&1["kid"] == kid))
          end

        key ->
          key
      end
    end
  end

  defp load_keys(issuer) do
    case Req.get(issuer <> "/cdn-cgi/access/certs",
           redirect: false,
           retry: false,
           connect_options: [timeout: 3000],
           receive_timeout: 3000
         ) do
      {:ok, %{status: 200, body: %{"keys" => keys}}} when is_list(keys) ->
        case Enum.filter(keys, &access_signing_key?/1) do
          [_ | _] = valid -> {:ok, valid}
          [] -> :error
        end

      _ ->
        :error
    end
  end

  defp access_signing_key?(%{"kid" => kid, "kty" => "RSA"} = key) do
    is_binary(kid) and byte_size(kid) in 1..255 and
      Map.get(key, "use", "sig") == "sig" and
      Map.get(key, "alg", "RS256") == "RS256" and
      case Map.get(key, "key_ops", ["verify"]) do
        operations when is_list(operations) -> "verify" in operations
        _ -> false
      end
  end

  defp access_signing_key?(_), do: false

  def linked_user({issuer, sub}),
    do: Repo.get_by(User, access_issuer: issuer, access_subject: sub, status: :active)

  def change_link(scope, token, password, identity) do
    with %Scope{user: %User{} = user} <- scope,
         true <- SignInPolicy.fresh_for_changes?(scope) and User.valid_password?(user, password) do
      Repo.transact(
        fn ->
          with %User{} = current <- Accounts.user_for_security_change(scope, token),
               true <- is_nil(identity) or is_nil(current.access_subject) do
            {issuer, subject} = identity || {nil, nil}

            result =
              current
              |> change(access_issuer: issuer, access_subject: subject)
              |> unique_constraint([:access_issuer, :access_subject])
              |> Repo.update()

            case {identity, result} do
              {nil, {:ok, user}} -> {:ok, {user, Accounts.revoke_credentials(user.id)}}
              {_, result} -> result
            end
          else
            _ -> {:error, :stale}
          end
        end,
        mode: :immediate
      )
    else
      _ -> {:error, :credentials}
    end
  end
end
