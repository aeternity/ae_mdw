defmodule AeMdw.Db.Sync.ObjectKeys do
  @moduledoc """
  Counts active and inactive names and oracles, accounts and contracts.

  Writes to the name, oracle and account creation tables go through put/3 and
  delete/3, which keep each table's count in Model.Stat. The counts are
  recounted at startup when the last synced generation didn't record them.
  """

  alias AeMdw.Blocks
  alias AeMdw.Db.Model
  alias AeMdw.Db.State
  alias AeMdw.Log
  alias AeMdw.Node.Db
  alias AeMdw.Sync.SyncingQueue
  alias AeMdw.Txs

  require Model

  @type table() ::
          Model.ActiveName
          | Model.InactiveName
          | Model.ActiveOracle
          | Model.InactiveOracle
          | Model.AccountCreation

  @count_keys %{
    Model.ActiveName => :active_names_count,
    Model.InactiveName => :inactive_names_count,
    Model.ActiveOracle => :active_oracles_count,
    Model.InactiveOracle => :inactive_oracles_count,
    Model.AccountCreation => :accounts_count
  }

  # The stamp lists the counted tables, so a start after a version that counted
  # other tables recounts.
  @counted_at_key :object_counts_at
  @counted_keys @count_keys |> Map.values() |> Enum.sort()

  @spec load() :: :ok
  def load do
    SyncingQueue.push(fn ->
      _state = recount_if_stale(State.new())
      :ok
    end)
  end

  @doc """
  Recounts the tables unless the last synced generation recorded the counts.
  Runs before syncing starts.
  """
  @spec recount_if_stale(State.t()) :: State.t()
  def recount_if_stale(state) do
    counted_at = synced_at(state)

    case State.get(state, Model.Stat, @counted_at_key) do
      {:ok, Model.stat(payload: ^counted_at)} ->
        state

      _stale_or_not_found ->
        {time, state} =
          :timer.tc(fn ->
            Enum.reduce(@count_keys, state, fn {table, count_key}, state ->
              State.put(
                state,
                Model.Stat,
                Model.stat(index: count_key, payload: State.count_keys(state, table))
              )
            end)
          end)

        Log.info("[object_keys] recounted names, oracles and accounts in #{div(time, 1_000)}ms")

        State.put(state, Model.Stat, Model.stat(index: @counted_at_key, payload: counted_at))
    end
  end

  @doc """
  Records that the counts are up to date at the end of this generation.
  """
  @spec put_counted_at(State.t(), Blocks.height(), Txs.txi()) :: State.t()
  def put_counted_at(state, height, next_txi),
    do:
      State.put(
        state,
        Model.Stat,
        Model.stat(index: @counted_at_key, payload: counted_at(height, next_txi))
      )

  @spec put(State.t(), table(), Model.name() | Model.oracle() | Model.account_creation()) ::
          State.t()
  def put(state, table, record) do
    if State.exists?(state, table, elem(record, 1)) do
      State.put(state, table, record)
    else
      state
      |> update_count(table, 1)
      |> State.put(table, record)
    end
  end

  @spec delete(State.t(), table(), Db.pubkey() | String.t()) :: State.t()
  def delete(state, table, key) do
    if State.exists?(state, table, key) do
      state
      |> update_count(table, -1)
      |> State.delete(table, key)
    else
      State.delete(state, table, key)
    end
  end

  @spec count(State.t(), table()) :: non_neg_integer()
  def count(state, table) do
    case State.get(state, Model.Stat, Map.fetch!(@count_keys, table)) do
      {:ok, Model.stat(payload: count)} -> count
      :not_found -> 0
    end
  end

  defp update_count(state, table, delta) do
    count_key = Map.fetch!(@count_keys, table)

    State.update(
      state,
      Model.Stat,
      count_key,
      fn Model.stat(payload: count) = stat -> Model.stat(stat, payload: count + delta) end,
      Model.stat(index: count_key, payload: 0)
    )
  end

  defp synced_at(state) do
    next_txi =
      case State.prev(state, Model.Tx, nil) do
        {:ok, txi} -> txi + 1
        :none -> 0
      end

    counted_at(State.height(state), next_txi)
  end

  defp counted_at(height, next_txi), do: {height, next_txi, @counted_keys}
end
