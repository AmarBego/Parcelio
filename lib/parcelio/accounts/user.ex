defmodule Parcelio.Accounts.User do
  use Ecto.Schema
  import Ecto.Changeset

  @external_resource Path.expand("../../../priv/passwords/common.sha256", __DIR__)
  @blocked_passwords for <<digest::binary-size(32) <- File.read!(@external_resource)>>,
                       into: MapSet.new(),
                       do: digest

  schema "users" do
    field :grant_generation, :integer, default: 0
    field :access_issuer, :string
    field :access_subject, :string, redact: true
    field :email, :string
    field :display_name, :string
    field :accent_color, :string
    field :role, Ecto.Enum, values: [:administrator, :member], default: :member
    field :status, Ecto.Enum, values: [:active, :disabled], default: :active
    field :password, :string, virtual: true, redact: true
    field :hashed_password, :string, redact: true
    field :polling_mode, Ecto.Enum, values: [:adaptive, :fixed], default: :adaptive
    field :notification_preferences, :map, default: %{}
    field :confirmed_at, :utc_datetime
    field :auth_method, :string, virtual: true, default: "password"
    field :auth_acr, :string, virtual: true
    field :authenticated_at, :utc_datetime, virtual: true

    timestamps(type: :utc_datetime)
  end

  def display_name(%{display_name: name, email: email}) do
    name || email |> String.split("@", parts: 2) |> hd()
  end

  def initials(user) do
    user
    |> display_name()
    |> String.split()
    |> Enum.take(2)
    |> Enum.map_join(&String.first/1)
    |> String.upcase()
  end

  def registration_changeset(user, attrs) do
    user
    |> cast(attrs, [:display_name])
    |> update_change(:display_name, &String.trim/1)
    |> validate_length(:display_name, max: 80)
    |> email_changeset(attrs, validate_unique: false)
    |> unique_constraint(:email)
    |> password_changeset(attrs)
    |> confirm_changeset()
  end

  @doc """
  A user changeset for registering or changing the email.

  It requires the email to change otherwise an error is added.

  ## Options

    * `:validate_unique` - Set to false if you don't want to validate the
      uniqueness of the email, useful when displaying live validations.
      Defaults to `true`.
  """
  def email_changeset(user, attrs, opts \\ []) do
    user
    |> cast(attrs, [:email])
    |> update_change(:email, &(&1 |> String.trim() |> String.downcase()))
    |> validate_email(opts)
  end

  defp validate_email(changeset, opts) do
    changeset =
      changeset
      |> validate_required([:email])
      |> validate_format(:email, ~r/^[^@,;\s]+@[^@,;\s]+$/,
        message: "must have the @ sign and no spaces"
      )
      |> validate_length(:email, max: 160)

    if Keyword.get(opts, :validate_unique, true) do
      changeset
      |> unsafe_validate_unique(:email, Parcelio.Repo)
      |> unique_constraint(:email)
      |> validate_email_changed()
    else
      changeset
    end
  end

  defp validate_email_changed(changeset) do
    if get_field(changeset, :email) && get_change(changeset, :email) == nil do
      add_error(changeset, :email, "did not change")
    else
      changeset
    end
  end

  @doc """
  A user changeset for changing the password.

  It is important to validate the length of the password, as long passwords may
  be very expensive to hash for certain algorithms.

  ## Options

    * `:hash_password` - Hashes the password so it can be stored securely
      in the database and ensures the password field is cleared to prevent
      leaks in the logs. If password hashing is not needed and clearing the
      password field is not desired (like when using this changeset for
      validations on a LiveView form), this option can be set to `false`.
      Defaults to `true`.
  """
  def password_changeset(user, attrs, opts \\ []) do
    user
    |> cast(attrs, [:password])
    |> validate_confirmation(:password,
      message: "does not match password",
      required: Keyword.get(opts, :require_confirmation, false)
    )
    |> validate_password(opts)
  end

  defp validate_password(changeset, opts) do
    changeset
    |> validate_required([:password])
    |> validate_length(:password, min: 15, max: 72)
    |> validate_length(:password, max: 72, count: :bytes)
    |> validate_change(:password, fn :password, password ->
      if String.contains?(password, <<0>>),
        do: [password: "contains an invalid character"],
        else: []
    end)
    |> validate_change(:password, fn :password, password ->
      if byte_size(password) <= 72 and
           MapSet.member?(@blocked_passwords, :crypto.hash(:sha256, String.downcase(password))),
         do: [password: "appears in a common-password list. Choose another password"],
         else: []
    end)
    |> maybe_hash_password(opts)
  end

  defp maybe_hash_password(changeset, opts) do
    hash_password? = Keyword.get(opts, :hash_password, true)
    password = get_change(changeset, :password)

    if hash_password? && password && changeset.valid? do
      changeset
      |> put_change(:hashed_password, Bcrypt.hash_pwd_salt(password))
      |> delete_change(:password)
    else
      changeset
    end
  end

  @doc """
  Confirms the account by setting `confirmed_at`.
  """
  def confirm_changeset(user) do
    now = DateTime.utc_now(:second)
    change(user, confirmed_at: now)
  end

  @doc """
  Verifies the password.

  If there is no user or the user doesn't have a password, we call
  `Bcrypt.no_user_verify/0` to avoid timing attacks.
  """
  def valid_password?(user, password) do
    supported_password?(password) and check_hash(user, password)
  end

  def supported_password?(password) when is_binary(password) and byte_size(password) in 1..72,
    do: :binary.match(password, <<0>>) == :nomatch

  def supported_password?(_), do: false

  defp check_hash(%__MODULE__{hashed_password: hash}, password) when is_binary(hash),
    do: Bcrypt.verify_pass(password, hash)

  defp check_hash(_, _) do
    Bcrypt.no_user_verify()
    false
  end
end
