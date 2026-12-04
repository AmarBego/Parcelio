defmodule Parcelio.Accounts.UserToken do
  use Ecto.Schema
  import Ecto.Query
  alias Parcelio.Accounts.UserToken

  @rand_size 32

  @session_validity_in_days 14

  schema "users_tokens" do
    field :token, :binary
    field :session_family, :binary
    field :family_started_at, :utc_datetime
    field :context, :string
    field :auth_method, :string, default: "password"
    field :auth_acr, :string
    field :authenticated_at, :utc_datetime
    belongs_to :user, Parcelio.Accounts.User

    timestamps(type: :utc_datetime, updated_at: false)
  end

  @doc """
  Generates a token that will be stored in a signed place,
  such as session or cookie. As they are signed, those
  tokens do not need to be hashed.

  The reason why we store session tokens in the database, even
  though Phoenix already provides a session cookie, is because
  Phoenix's default session cookies are not persisted, they are
  simply signed and potentially encrypted. This means they are
  valid indefinitely, unless you change the signing/encryption
  salt.

  Therefore, storing them allows individual user
  sessions to be expired. The token system can also be extended
  to store additional data, such as the device used for logging in.
  You could then use this information to display all valid sessions
  and devices in the UI and allow users to explicitly expire any
  session they deem invalid.
  """
  def build_session_token(user) do
    token = :crypto.strong_rand_bytes(@rand_size)
    dt = user.authenticated_at || DateTime.utc_now(:second)
    now = DateTime.utc_now(:second)

    {token,
     %UserToken{
       token: token,
       context: "session",
       user_id: user.id,
       authenticated_at: dt,
       session_family: :crypto.strong_rand_bytes(32),
       family_started_at: now
     }}
  end

  @doc """
  Checks if the token is valid and returns its underlying lookup query.

  The query returns the user found by the token, if any, along with the token's creation time.

  The token is valid if it matches the value in the database and it has
  not expired (after @session_validity_in_days).
  """
  def verify_session_token_query(token) do
    query =
      from token in by_token_and_context_query(token, "session"),
        join: user in assoc(token, :user),
        where:
          token.inserted_at > ago(@session_validity_in_days, "day") and
            token.family_started_at > ago(30, "day") and user.status == :active,
        select:
          {%{
             user
             | authenticated_at: token.authenticated_at,
               auth_method: token.auth_method,
               auth_acr: token.auth_acr
           }, token.inserted_at}

    {:ok, query}
  end

  defp by_token_and_context_query(token, context) do
    from UserToken, where: [token: ^token, context: ^context]
  end
end
