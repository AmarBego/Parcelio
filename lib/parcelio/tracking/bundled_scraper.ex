defmodule Parcelio.Tracking.BundledScraper do
  @moduledoc false
  use GenServer
  require Logger

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil)

  @impl true
  def init(nil) do
    # The pinned image ships the same catalog that the HTTP service exposes.
    if Parcelio.Tracking.Engine.load_catalog_file("/app/data/catalog.json") != :ok do
      Logger.warning("Bundled carrier catalog unavailable at startup. Waiting for the scraper.")
    end

    {:ok, nil, {:continue, :start}}
  end

  @impl true
  def handle_continue(:start, nil), do: {:noreply, open_scraper()}

  @impl true
  def handle_info(:start, nil), do: {:noreply, open_scraper()}

  def handle_info({port, {:data, _}}, port), do: {:noreply, port}

  def handle_info({port, {:exit_status, _}}, port), do: {:noreply, retry()}

  defp open_scraper do
    # Close the scraper when OTP closes its input pipe.
    watch_parent =
      "data:text/javascript,process.stdin.resume();process.stdin.once('end',()=>process.kill(process.pid,'SIGTERM'))"

    Port.open({:spawn_executable, ~c"/usr/local/bin/node"}, [
      :binary,
      :exit_status,
      :stderr_to_stdout,
      {:cd, ~c"/app"},
      {:args, ["--import", watch_parent, "dist/cli/index.js", "serve"]},
      {:env, [{~c"HOST", ~c"127.0.0.1"}, {~c"PORT", ~c"8080"}]}
    ])
  rescue
    ErlangError -> retry()
  end

  defp retry do
    Logger.warning("Bundled scraper is unavailable. Retrying in five seconds.")
    Process.send_after(self(), :start, :timer.seconds(5))
    nil
  end
end
