defmodule Parcelio.Maintenance.Snapshot do
  @moduledoc false

  alias Parcelio.Maintenance.{Database, Storage}

  @id ~r/\A\d{8}T\d{6}Z-[0-9a-f]{24}\z/
  @digest ~r/\A[0-9a-f]{64}\z/
  @reasons ~w(automatic manual pre-upgrade)

  def id?(id), do: is_binary(id) and Regex.match?(@id, id)

  def inventory(root, published_id \\ nil) do
    with :ok <- Storage.directory(root),
         {:ok, names} <- File.ls(root) do
      {:ok,
       names
       |> Enum.filter(&id?/1)
       |> Enum.flat_map(fn id ->
         case manifest(Path.join(root, id)) do
           {:ok, %{"id" => ^id} = entry} -> [entry]
           _ -> []
         end
       end)
       |> Enum.sort_by(&{&1["created_at"], &1["id"] == published_id, &1["id"]}, :desc)}
    end
  end

  def create(root, database, reason, opts \\ []) when reason in @reasons do
    now = Keyword.get_lazy(opts, :now, &DateTime.utc_now/0) |> DateTime.truncate(:second)
    id = Calendar.strftime(now, "%Y%m%dT%H%M%SZ") <> "-" <> Storage.random_id()
    target = Path.join(root, id)
    Storage.clean_staging(root, ~r/\A\.parcelio-(snapshot|retired|write)-[0-9a-f]{24}\z/)

    Storage.temporary(root, ".parcelio-snapshot-", fn stage ->
      data = Path.join(stage, "database.sqlite3")

      with {:ok, stat} <- Storage.regular(database),
           :ok <- Storage.require_space(root, stat.size + wal_size(database)),
           :ok <- Database.copy(database, data),
           {:ok, versions} <- Database.verify(data),
           {:ok, hash} <- Storage.hash(data),
           {:ok, stat} <- Storage.regular(data),
           {:ok, entry} <- sign(new_manifest(id, reason, now, versions, opts, hash, stat.size)),
           :ok <- Storage.write_json(Path.join(stage, "manifest.json"), entry),
           {:ok, ^entry} <- verify(stage),
           :ok <- Storage.sync_directory(stage),
           {:error, :enoent} <- File.lstat(target),
           :ok <- publish(stage, target, root) do
        {:ok, entry}
      else
        {:ok, _} -> {:error, :publication_conflict}
        error -> error
      end
    end)
  end

  defp publish(stage, target, root) do
    with :ok <- File.rename(stage, target) do
      case Storage.sync_directory(root) do
        :ok ->
          :ok

        {:error, reason} ->
          File.rename(target, stage)
          {:error, reason}
      end
    end
  end

  defp new_manifest(id, reason, now, versions, opts, hash, size) do
    %{
      "format" => 1,
      "id" => id,
      "created_at" => DateTime.to_iso8601(now),
      "reason" => reason,
      "app_version" => Keyword.get(opts, :source_version, app_version()),
      "target_version" => if(reason == "pre-upgrade", do: app_version()),
      "revision" =>
        Keyword.get(opts, :source_revision, System.get_env("PARCELIO_SOURCE_REVISION", "unknown")),
      "migrations" => versions,
      "bytes" => size,
      "sha256" => hash
    }
  end

  defp wal_size(path) do
    case Storage.regular(path <> "-wal") do
      {:ok, %{size: size}} -> size
      _ -> 0
    end
  end

  def verify(path) do
    data = Path.join(path, "database.sqlite3")

    with {:ok, %{"sha256" => hash, "bytes" => size, "migrations" => versions} = entry} <-
           manifest(path),
         {:ok, %{size: ^size}} <- Storage.regular(data),
         {:ok, ^hash} <- Storage.hash(data),
         {:ok, ^versions} <- Database.verify(data) do
      {:ok, entry}
    else
      {:error, _} = error -> error
      _ -> {:error, :snapshot_mismatch}
    end
  end

  defp manifest(path) do
    with :ok <- Storage.directory(path),
         {:ok, files} <- File.ls(path),
         true <- Enum.sort(files) == ["database.sqlite3", "manifest.json"],
         {:ok, entry} <- Storage.read_json(Path.join(path, "manifest.json")),
         true <- valid_manifest?(entry),
         {:ok, %{size: size}} <- Storage.regular(Path.join(path, "database.sqlite3")),
         true <- entry["bytes"] == size,
         :ok <- authenticate(entry) do
      {:ok, entry}
    else
      {:error, _} = error -> error
      _ -> {:error, :invalid_manifest}
    end
  end

  defp valid_manifest?(
         %{
           "format" => 1,
           "id" => id,
           "created_at" => at,
           "reason" => reason,
           "app_version" => version,
           "target_version" => target,
           "revision" => revision,
           "migrations" => migrations,
           "bytes" => size,
           "sha256" => checksum,
           "authentication" => tag
         } = manifest
       )
       when map_size(manifest) == 11 and is_binary(at) and reason in @reasons and
              is_binary(version) and is_binary(revision) and is_list(migrations) and
              is_integer(size) and size > 0 and is_binary(checksum) and is_binary(tag) do
    id?(id) and match?({:ok, _, 0}, DateTime.from_iso8601(at)) and
      (version == "unknown" or match?({:ok, _}, Version.parse(version))) and
      valid_target?(reason, target) and byte_size(revision) <= 128 and
      Enum.all?(migrations, &is_integer/1) and Database.supported?(migrations) and
      Regex.match?(@digest, checksum) and Regex.match?(@digest, tag)
  end

  defp valid_manifest?(_), do: false

  defp valid_target?("pre-upgrade", target) when is_binary(target),
    do: match?({:ok, _}, Version.parse(target))

  defp valid_target?(reason, nil) when reason != "pre-upgrade", do: true
  defp valid_target?(_, _), do: false

  def app_version, do: Application.spec(:parcelio, :vsn) |> to_string()

  def authenticate(%{"authentication" => expected} = entry) do
    with {:ok, tag} <- authentication(Map.delete(entry, "authentication")),
         true <- Plug.Crypto.secure_compare(expected, tag) do
      :ok
    else
      _ -> {:error, :backup_secret_mismatch}
    end
  end

  defp sign(entry) do
    with {:ok, tag} <- authentication(entry), do: {:ok, Map.put(entry, "authentication", tag)}
  end

  defp authentication(entry) do
    secret = Application.get_env(:parcelio, ParcelioWeb.Endpoint, [])[:secret_key_base]

    if is_binary(secret) and byte_size(secret) >= 32 do
      message = [
        "parcelio recovery manifest v1\n",
        Jason.encode!(Enum.map(Enum.sort(entry), &Tuple.to_list/1))
      ]

      {:ok, Base.encode16(:crypto.mac(:hmac, :sha256, secret, message), case: :lower)}
    else
      {:error, :backup_secret_missing}
    end
  end

  def retain(root, preferences, published_id \\ nil) do
    with {:ok, entries} <- inventory(root, published_id) do
      routine =
        Enum.filter(entries, fn entry ->
          entry["reason"] != "pre-upgrade" and
            match?({:ok, _}, verify(Path.join(root, entry["id"])))
        end)

      keep =
        Enum.take(routine, 1) ++
          bucket(routine, :daily, preferences.daily, preferences.timezone) ++
          bucket(routine, :weekly, preferences.weekly, preferences.timezone) ++
          bucket(routine, :monthly, preferences.monthly, preferences.timezone)

      keep_ids = keep |> MapSet.new(& &1["id"]) |> MapSet.put(published_id)

      routine
      |> Enum.reject(&MapSet.member?(keep_ids, &1["id"]))
      |> Enum.reduce_while(:ok, fn entry, :ok ->
        if retire(root, entry["id"]) == :ok do
          {:cont, :ok}
        else
          {:halt, {:error, :retention_failed}}
        end
      end)
    end
  end

  def remove(root, id) do
    with {:ok, %{"id" => ^id}} <- verify(Path.join(root, id)),
         {:ok, entries} <- inventory(root),
         true <-
           Enum.any?(entries, fn entry ->
             entry["id"] != id and match?({:ok, _}, verify(Path.join(root, entry["id"])))
           end) do
      retire(root, id)
    else
      false -> {:error, :last_recovery_point}
      {:ok, _} -> {:error, :invalid_backup_id}
      error -> error
    end
  end

  defp retire(root, id) do
    path = Path.join(root, id)
    retired = Path.join(root, ".parcelio-retired-" <> Storage.random_id())

    with :ok <- File.rename(path, retired),
         :ok <- Storage.sync_directory(root),
         {:ok, _} <- File.rm_rf(retired) do
      :ok
    end
  end

  defp bucket(entries, period, limit, timezone) do
    entries
    |> Enum.uniq_by(fn %{"created_at" => iso} ->
      {:ok, time, _} = DateTime.from_iso8601(iso)
      date = time |> DateTime.shift_zone!(timezone) |> DateTime.to_date()

      case period do
        :daily -> date
        :weekly -> Date.beginning_of_week(date)
        :monthly -> {date.year, date.month}
      end
    end)
    |> Enum.take(limit)
  end
end
