defmodule Parcelio.Maintenance.Storage do
  @moduledoc false

  def private_directory(path) do
    case File.mkdir(path) do
      :ok -> File.chmod(path, 0o700)
      {:error, :eexist} -> directory(path)
      error -> error
    end
  end

  def directory(path) do
    case File.lstat(path) do
      {:ok, %{type: :directory}} -> :ok
      {:ok, _} -> {:error, :unsafe_path}
      error -> error
    end
  end

  def regular(path) do
    case File.lstat(path) do
      {:ok, %{type: :regular}} = result -> result
      {:ok, _} -> {:error, :unsafe_path}
      error -> error
    end
  end

  def temporary(parent, prefix, fun) do
    path = Path.join(parent, prefix <> random_id())

    with :ok <- File.mkdir(path) do
      try do
        with :ok <- File.chmod(path, 0o700), do: fun.(path)
      after
        File.rm_rf(path)
      end
    end
  end

  def random_id, do: Base.encode16(:crypto.strong_rand_bytes(12), case: :lower)

  def clean_staging(parent, pattern) do
    case File.ls(parent) do
      {:ok, names} ->
        for name <- names,
            Regex.match?(pattern, name),
            path = Path.join(parent, name),
            directory(path) == :ok do
          File.rm_rf(path)
        end

      _ ->
        :ok
    end
  end

  def read_json(path) do
    with {:ok, %{size: size}} when size in 1..65_536 <- regular(path),
         {:ok, content} <- File.read(path),
         {:ok, value} when is_map(value) <- Jason.decode(content) do
      {:ok, value}
    else
      {:error, :enoent} -> {:error, :enoent}
      _ -> {:error, :invalid_metadata}
    end
  end

  def write_json(path, value) do
    parent = Path.dirname(path)

    temporary(parent, ".parcelio-write-", fn stage ->
      file = Path.join(stage, "metadata")

      with :ok <- File.write(file, Jason.encode!(value), [:exclusive]),
           :ok <- File.chmod(file, 0o600),
           :ok <- sync(file),
           :ok <- File.rename(file, path) do
        sync_directory(parent)
      end
    end)
  end

  def sync(path), do: sync_open(path, [:read, :raw])
  def sync_directory(path), do: sync_open(path, [:read, :raw, :directory])

  defp sync_open(path, modes) do
    with {:ok, fd} <- :file.open(path, modes) do
      try do
        :file.sync(fd)
      after
        :file.close(fd)
      end
    end
  end

  def hash(path) do
    digest =
      path
      |> File.stream!(262_144)
      |> Enum.reduce(:crypto.hash_init(:sha256), &:crypto.hash_update(&2, &1))
      |> :crypto.hash_final()
      |> Base.encode16(case: :lower)

    {:ok, digest}
  rescue
    error in File.Error -> {:error, error.reason}
  end

  def require_space(path, bytes) do
    case System.cmd("df", ["-Pk", "--", path], stderr_to_stdout: true) do
      {output, 0} ->
        with [line] <- output |> String.split("\n", trim: true) |> Enum.drop(1),
             [_, _, _, free | _] <- String.split(line),
             {blocks, ""} <- Integer.parse(free),
             true <- blocks * 1024 >= bytes + 8 * 1024 * 1024 do
          :ok
        else
          _ -> {:error, :insufficient_storage}
        end

      _ ->
        {:error, :storage_unavailable}
    end
  end

  def separate_mount(root, data_directory) do
    with {:ok, backup} <- File.stat(root),
         {:ok, data} <- File.stat(data_directory) do
      cond do
        {backup.major_device, backup.inode} == {data.major_device, data.inode} ->
          {:error, :backup_path_required}

        System.get_env("PARCELIO_CONTAINER") == "1" ->
          case System.cmd("mountpoint", ["-q", "--", root]) do
            {_, 0} -> :ok
            _ -> {:error, :backup_mount_required}
          end

        true ->
          :ok
      end
    end
  end

  def with_lock(path, fun) do
    with {:ok, port} <- acquire(path) do
      try do
        fun.()
      after
        release(port)
      end
    end
  end

  defp acquire(path) do
    case System.find_executable("flock") do
      nil ->
        {:error, :lock_unavailable}

      executable ->
        port =
          Port.open({:spawn_executable, executable}, [
            :binary,
            :exit_status,
            {:line, 64},
            args: [
              "-n",
              "-E",
              "75",
              "--no-fork",
              path,
              "sh",
              "-c",
              "echo locked; IFS= read -r _ || :"
            ]
          ])

        receive do
          {^port, {:data, {:eol, "locked"}}} -> {:ok, port}
          {^port, {:exit_status, 75}} -> {:error, :operation_in_progress}
          {^port, {:exit_status, _}} -> {:error, :lock_unavailable}
        after
          5_000 ->
            if Port.info(port), do: Port.close(port)
            {:error, :lock_unavailable}
        end
    end
  end

  defp release(port) do
    if Port.info(port) do
      Port.command(port, "release\n")

      receive do
        {^port, {:exit_status, _}} -> :ok
      after
        1_000 -> if Port.info(port), do: Port.close(port)
      end
    end
  rescue
    ArgumentError -> :ok
  end
end
