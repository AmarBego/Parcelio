defmodule Parcelio.Maintenance.Command do
  @moduledoc false

  alias Parcelio.Maintenance
  alias Parcelio.Maintenance.{Boot, Restore, Snapshot}

  def main do
    Application.load(:parcelio)

    case dispatch(System.argv()) do
      {:ok, result} ->
        path = System.fetch_env!("PARCELIO_MAINTENANCE_OUTPUT")
        File.write!(path, [Jason.encode!(printable(result)), "\n"])

      {:error, error} ->
        IO.puts(:stderr, "Parcelio maintenance: " <> Maintenance.error_code(error))
        System.halt(1)
    end
  rescue
    _ ->
      IO.puts(:stderr, "Parcelio maintenance: operation failed. See the recovery guide.")
      System.halt(1)
  end

  defp printable(%{"authentication" => _} = entry), do: Map.delete(entry, "authentication")
  defp printable(entries) when is_list(entries), do: Enum.map(entries, &printable/1)
  defp printable(value), do: value

  defp dispatch(["backup"]), do: Maintenance.create("manual")
  defp dispatch(["automatic"]), do: Maintenance.create("automatic")
  defp dispatch(["verify", id]), do: Maintenance.verify(id)
  defp dispatch(["verify-path", path]), do: Snapshot.verify(Path.expand(path))
  defp dispatch(["list"]), do: Snapshot.inventory(Maintenance.root())

  defp dispatch(["inspect"]) do
    with {:ok, boot} <- Boot.journal() do
      {:ok, %{startup: boot, backup: Maintenance.operation(), version: Maintenance.version()}}
    end
  end

  defp dispatch(["restore", source, "--confirm"]), do: Restore.run(Path.expand(source))
  defp dispatch(["restore" | _]), do: {:error, :restore_requires_confirmation}

  defp dispatch(["remove", id, "--confirm"]) do
    if Snapshot.id?(id) do
      Maintenance.with_storage(fn root ->
        with :ok <- Snapshot.remove(root, id), do: {:ok, %{removed: id}}
      end)
    else
      {:error, :invalid_backup_id}
    end
  end

  defp dispatch(_),
    do:
      {:error,
       :usage_list_inspect_backup_verify_id_verify_path_remove_id_confirm_restore_path_confirm}
end
