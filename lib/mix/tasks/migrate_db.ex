defmodule Mix.Tasks.MigrateDb do
  @moduledoc """
  Executes new database migrations present in priv/migrations likewise Ecto.
  """
  use Mix.Task

  alias AeMdw.Database
  alias AeMdw.Db.Model
  alias AeMdw.Db.State
  alias AeMdw.Log
  alias AeMdw.Sync.Server

  require Model

  @table Model.Migrations

  @version_len 14

  @migrations_code_path "migrations/*.ex"

  def run(from_startup?) when is_boolean(from_startup?), do: run([to_string(from_startup?)])

  @impl Mix.Task
  def run(args) do
    from_startup? = (List.first(args) || "false") |> String.to_existing_atom()

    if not from_startup? do
      {:ok, _pid} = :net_kernel.start([:aeternity@localhost, :shortnames])
      {:ok, _started_apps} = :ae_plugin_utils.start_aecore()
      :lager.set_loglevel(:epoch_sync_lager_event, :lager_console_backend, :undefined, :error)
      :lager.set_loglevel(:lager_console_backend, :error)
    end

    Log.info("================================================================================")

    :ok = Code.put_compiler_option(:ignore_module_conflict, true)

    new_migrations = list_new_migrations()

    # one migration at a time: an async one is awaited before the next starts
    _last_async =
      Enum.reduce(new_migrations, nil, fn migration, async_pid ->
        await_async(async_pid)
        apply_migration!(migration, from_startup?)
      end)

    applied_count = length(new_migrations)

    :ok = Code.put_compiler_option(:ignore_module_conflict, false)

    if applied_count <= 0 do
      Log.info("migrations are up to date")
    end

    {:ok, applied_count}
  end

  @spec list_new_migrations() :: [{integer(), String.t()}]
  def list_new_migrations() do
    all_migrations = Database.all_keys(Model.Migrations)

    "#{:code.priv_dir(:ae_mdw)}/#{@migrations_code_path}"
    |> Path.wildcard()
    |> Enum.map(fn path ->
      version =
        path
        |> Path.basename()
        |> String.slice(0..(@version_len - 1))

      {String.to_integer(version), path}
    end)
    |> Enum.filter(fn {version, _path} -> version not in all_migrations end)
    |> Enum.sort_by(fn {version, _path} -> version end)
  end

  @spec apply_migration!({integer(), String.t()}, boolean()) :: pid() | nil
  defp apply_migration!({version, path}, from_startup?) do
    {module, _bytecode} =
      path
      |> Code.require_file()
      |> List.last()

    state = State.new()

    Log.info("applying version #{version} with #{module}...")
    begin = DateTime.utc_now()

    case module.run(state, from_startup?) do
      {:ok, total_count} ->
        duration = DateTime.diff(DateTime.utc_now(), begin)
        Log.info("total #{total_count} in #{duration} seconds")
        write_migration_record(version)
        Log.info("applied version #{version}")
        nil

      {:async, async_migrations} ->
        # Run migration in a supervised task so syncing can proceed concurrently.
        # The version record is written only after all tasks complete; a crash
        # leaves the version unrecorded and the migration re-runs on next boot.
        {:ok, pid} =
          Server.task_supervisor()
          |> Task.Supervisor.start_child(fn ->
            Enum.each(async_migrations, & &1.())
            write_migration_record(version)
            Log.info("async applied version #{version}")
          end)

        count = length(async_migrations)
        duration = DateTime.diff(DateTime.utc_now(), begin)
        Log.info("total #{count} async tasks started in #{duration} seconds")
        pid
    end
  end

  defp await_async(nil), do: :ok

  defp await_async(pid) do
    ref = Process.monitor(pid)

    if Process.alive?(pid), do: Log.info("waiting for the async migration before the next one")

    receive do
      {:DOWN, ^ref, :process, ^pid, _reason} -> :ok
    end
  end

  defp write_migration_record(version) do
    Database.dirty_write(
      @table,
      Model.migrations(index: version, inserted_at: DateTime.utc_now())
    )
  end
end
