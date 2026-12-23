defmodule AeMdw.AccountCounters do
  @moduledoc """
  Counters of what is listed for an account.

  The activities count is the one that can't be read off a single table, so it's stored up to
  a generation, by `AeMdw.Sync.ActivitiesCounter`, and only the activities after that
  generation are counted on request.
  """

  alias AeMdw.Activities
  alias AeMdw.Aex141
  alias AeMdw.Aex9
  alias AeMdw.Blocks
  alias AeMdw.Collection
  alias AeMdw.Db.Model
  alias AeMdw.Db.State
  alias AeMdw.Db.Util, as: DbUtil
  alias AeMdw.Db.WriteMutation
  alias AeMdw.Names
  alias AeMdw.Node.Db
  alias AeMdw.Txs
  alias AeMdw.Util
  alias AeMdw.Validate

  require Model

  @typep pubkey() :: Db.pubkey()
  @typep height() :: Blocks.height()

  @origin_types [:contract_create_tx, :contract_call_tx, :ga_attach_tx]
  @max_request_count 50_000
  # accounts with more activities than the probe are counted by generation ranges, concurrently
  @probe_count 200_000
  @segment_gens 20_000

  @spec fetch_account_counters(State.t(), binary()) ::
          {:ok, map()} | {:error, AeMdw.Error.t()}
  def fetch_account_counters(state, account_id) do
    with {:ok, account_pk} <- Validate.id(account_id),
         {:ok, transactions} <- Txs.count(state, nil, %{"id" => account_id}) do
      aex9_tokens = Aex9.count_account_balances(state, account_pk)
      aex141_tokens = Aex141.count_owned_tokens(state, account_pk)

      {:ok,
       %{
         transactions: transactions,
         activities: activities_count(state, account_pk),
         aex9_tokens: aex9_tokens,
         aex141_tokens: aex141_tokens,
         tokens: aex9_tokens + aex141_tokens,
         active_names: Names.count_active_names(state, account_pk)
       }}
    end
  end

  @doc """
  The stored count plus the activities after the generation it was stored at, or nil when
  there are too many of them to be counted on request (until the next stored count).
  """
  @spec activities_count(State.t(), pubkey(), non_neg_integer()) :: non_neg_integer() | nil
  def activities_count(state, account_pk, max_count \\ @max_request_count) do
    {count, first_gen} = stored_count(state, account_pk)

    case DbUtil.last_gen(state) do
      {:ok, last_gen} when first_gen <= last_gen ->
        scope = {:gen, first_gen..last_gen//1}

        case Activities.count_activities(state, account_pk, scope, max_count) do
          new_count when new_count > max_count -> nil
          new_count -> count + new_count
        end

      _no_new_generations ->
        count
    end
  end

  @doc """
  The mutation that stores the activities count of the account up to the generation, or nil when
  there's nothing new to store.
  """
  @spec activities_count_mutation(State.t(), pubkey(), height()) :: WriteMutation.t() | nil
  def activities_count_mutation(state, account_pk, height) do
    case State.get(state, Model.ActivitiesCount, account_pk) do
      {:ok, Model.activities_count(height: stored_height)} when stored_height >= height ->
        nil

      {:ok, Model.activities_count(count: count, height: stored_height)} ->
        written_count(state, account_pk, count, stored_height + 1, height)

      :not_found ->
        written_count(state, account_pk, 0, 0, height)
    end
  end

  @doc """
  Everything that can have activities: accounts, contracts and oracles.
  """
  @spec tracked_ids(State.t()) :: Enumerable.t()
  def tracked_ids(state) do
    origins =
      Enum.map(@origin_types, fn type ->
        key_boundary = {{type, <<>>}, {type, Util.max_256bit_bin()}}

        state
        |> Collection.stream(Model.Origin, :forward, key_boundary, nil)
        |> Stream.map(fn {^type, pubkey} -> pubkey end)
      end)

    oracles =
      Enum.map([Model.ActiveOracle, Model.InactiveOracle], fn table ->
        Collection.stream(state, table, :forward, nil, nil)
      end)

    [Collection.stream(state, Model.AccountCreation, :forward, nil, nil) | origins ++ oracles]
    |> Stream.concat()
    |> Stream.uniq()
  end

  @doc """
  The exact number of activities of the account in the generations, splitting the count by
  generation ranges when the account has a huge number of them.
  """
  @spec count_delta(State.t(), pubkey(), height(), height(), pos_integer(), pos_integer()) ::
          non_neg_integer()
  def count_delta(
        state,
        account_pk,
        first_gen,
        last_gen,
        probe_count \\ @probe_count,
        segment_gens \\ @segment_gens
      ) do
    scope = {:gen, first_gen..last_gen//1}

    case Activities.count_activities(state, account_pk, scope, probe_count) do
      count when count <= probe_count ->
        count

      _many ->
        first_gen
        |> Stream.iterate(&(&1 + segment_gens))
        |> Enum.take_while(&(&1 <= last_gen))
        |> Task.async_stream(
          &Activities.count_activities(
            state,
            account_pk,
            {:gen, &1..min(&1 + segment_gens - 1, last_gen)//1}
          ),
          max_concurrency: max(div(System.schedulers_online(), 2), 1),
          ordered: false,
          timeout: :infinity
        )
        |> Enum.reduce(0, fn {:ok, count}, acc -> acc + count end)
    end
  end

  defp written_count(state, account_pk, count, first_gen, height) do
    new_count = count + count_delta(state, account_pk, first_gen, height)

    WriteMutation.new(
      Model.ActivitiesCount,
      Model.activities_count(index: account_pk, count: new_count, height: height)
    )
  end

  defp stored_count(state, account_pk) do
    case State.get(state, Model.ActivitiesCount, account_pk) do
      {:ok, Model.activities_count(count: count, height: height)} -> {count, height + 1}
      :not_found -> {0, 0}
    end
  end
end
