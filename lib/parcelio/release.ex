defmodule Parcelio.Release do
  @moduledoc "Database and local account commands for an application release."

  alias Parcelio.Accounts.Household
  alias Parcelio.Repo
  alias ParcelioWeb.HouseholdAccessController

  def setup do
    case with_repo(&Household.issue_setup/0) do
      {:ok, token} -> print_access(:setup, token)
      {:error, :initialized} -> raise "Parcelio has already been initialized."
    end
  end

  def recover_admin(email) do
    case with_repo(fn -> Household.recover_administrator(email) end) do
      {:ok, token} -> print_access(:recovery, token)
      {:error, :not_found} -> raise "No active administrator matches that email."
    end
  end

  def select_admin(email) do
    case with_repo(fn -> Household.select_administrator(email) end) do
      {:ok, user} ->
        IO.puts("Administrator selected for #{user.email}.")

      {:error, :selection_unavailable} ->
        raise "Select an existing account on an installation awaiting administrator selection."
    end
  end

  defp print_access(kind, token) do
    IO.puts(HouseholdAccessController.link_url(kind))
    IO.puts("One-time code: #{token}")
  end

  defp with_repo(fun) do
    Application.load(:parcelio)

    result =
      if System.get_env("RELEASE_NAME") do
        Parcelio.Maintenance.with_database_lock(fn ->
          with :ok <- Parcelio.Maintenance.Boot.current_schema(),
               {:ok, result, _} <- Ecto.Migrator.with_repo(Repo, fn _ -> fun.() end) do
            {:ok, result}
          end
        end)
      else
        {:ok, result, _} = Ecto.Migrator.with_repo(Repo, fn _ -> fun.() end)
        {:ok, result}
      end

    case result do
      {:ok, value} ->
        value

      {:error, _} ->
        raise "Parcelio's database is not ready. Check startup and maintenance status."
    end
  end
end
