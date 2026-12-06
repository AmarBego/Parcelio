defmodule Parcelio.Application do
  # See https://elixir.hexdocs.pm/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application
  require Logger

  @impl true
  def start(_type, _args) do
    case prepare_release() do
      :ok ->
        start_supervisor()

      {:error, reason} ->
        Logger.error(
          "Parcelio startup halted: #{inspect(reason)}. See the maintenance recovery guide."
        )

        {:error, :maintenance_required}
    end
  end

  defp prepare_release do
    if System.get_env("RELEASE_NAME"), do: Parcelio.Maintenance.Boot.prepare(), else: :ok
  end

  defp start_supervisor do
    case Parcelio.Tracking.Engine.load_bundled_catalog() do
      :ok -> :ok
      _ -> Logger.warning("The bundled carrier directory could not be loaded.")
    end

    children = [
      ParcelioWeb.Telemetry,
      Parcelio.Repo,
      {Phoenix.PubSub, name: Parcelio.PubSub},
      {Task.Supervisor, name: Parcelio.TaskSupervisor},
      ParcelioWeb.HouseholdRateLimit,
      ParcelioWeb.AuthAdmission,
      Parcelio.Accounts.Access,
      Parcelio.Accounts.OIDC.Attempts,
      Parcelio.Accounts.OIDC.ProviderCache,
      {ParcelioWeb.TrustedProxy.Peers,
       entries: Application.fetch_env!(:parcelio, :trusted_proxy_addresses)}
    ]

    children = children ++ [ParcelioWeb.Endpoint]

    children =
      if Application.get_env(:parcelio, :scheduler_enabled, true),
        do: children ++ [Parcelio.Tracking.Scheduler],
        else: children

    # See https://elixir.hexdocs.pm/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: Parcelio.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    ParcelioWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
