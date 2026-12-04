defmodule Parcelio.Accounts.SignInPolicy do
  @moduledoc "Host-controlled authentication requirements for individual household members."

  def protected?(email), do: email in Application.get_env(:parcelio, :oidc_required_emails, [])

  def allowed?(email, method, acr) do
    required = Application.get_env(:parcelio, :oidc_required_acr, [])
    !protected?(email) or (method == "oidc" and (required == [] or acr in required))
  end

  def fresh_for_changes?(%{user: user} = scope) do
    !protected?(user.email) or
      (allowed?(user.email, user.auth_method, user.auth_acr) and
         Parcelio.Accounts.recent_authentication?(scope))
  end
end
