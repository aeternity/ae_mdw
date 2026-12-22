defmodule AeMdw.Sync.ActivitiesCounter do
  @moduledoc """
  Stores the activities count of every account, contract and oracle up to a generation a bit
  behind the last synced one, so counting an account's activities only reads the newest ones.

  The first run counts everything, one chunk at a time, and a restart resumes where it was.
  """

  use GenServer

  alias AeMdw.AccountCounters
  alias AeMdw.Db.State
  alias AeMdw.Db.Util, as: DbUtil
  alias AeMdw.Log

  @interval :timer.hours(1)
  @initial_delay :timer.minutes(2)
  # the database may roll back a few generations
  @safe_gens 100
  @chunk_size 500

  @spec start_link(GenServer.options()) :: GenServer.on_start()
  def start_link(_opts), do: GenServer.start_link(__MODULE__, [], name: __MODULE__)

  @impl GenServer
  def init([]) do
    schedule(@initial_delay)

    {:ok, nil}
  end

  @impl GenServer
  def handle_info(:refresh, state) do
    _written = safe_refresh()

    schedule(@interval)

    {:noreply, state}
  end

  @doc """
  Stores the counts up to the generation that is `@safe_gens` behind the last synced one.
  """
  @spec refresh() :: non_neg_integer()
  def refresh do
    state = State.new()

    with {:ok, last_gen} <- DbUtil.last_gen(state),
         height when height >= 0 <- last_gen - @safe_gens do
      concurrency = max(div(System.schedulers_online(), 4), 1)
      {time, written} = :timer.tc(fn -> refresh(state, height, concurrency) end)

      Log.info(
        "[activities_counter] #{written} counts up to #{height} in #{div(time, 1_000_000)}s"
      )

      written
    else
      _too_few_generations -> 0
    end
  end

  defp safe_refresh do
    refresh()
  rescue
    exception ->
      Log.warn("[activities_counter] #{Exception.message(exception)}")
      0
  end

  defp refresh(state, height, concurrency) do
    state
    |> AccountCounters.tracked_ids()
    |> Stream.chunk_every(@chunk_size)
    |> Enum.reduce(0, fn pubkeys, written ->
      mutations =
        pubkeys
        |> Task.async_stream(&AccountCounters.activities_count_mutation(state, &1, height),
          max_concurrency: concurrency,
          ordered: false,
          timeout: :infinity
        )
        |> Enum.flat_map(fn
          {:ok, nil} -> []
          {:ok, mutation} -> [mutation]
        end)

      _state = State.commit_db(state, mutations)

      written + length(mutations)
    end)
  end

  defp schedule(delay), do: Process.send_after(self(), :refresh, delay)
end
