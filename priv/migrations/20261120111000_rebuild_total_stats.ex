defmodule AeMdw.Migrations.RebuildTotalStats do
  @moduledoc """
  Rebuilds the totals of the total stats that AddRomaAccountBalancesToTotalSupply
  zeroed up to the height where it ran, by rewriting each of them with only its
  total supply.

  As in StatsMutation, the total stat at a height holds the delta stats of the
  heights below it, which gives the rewards, contracts, locked and burned amounts and
  open channels. The names, oracles and auctions in progress are replayed from the
  periods in which each was active. The total supply was already complete.

  The contracts created in each delta stat are counted again from the origins of
  the contracts, as a generation could have recorded none of them. A contract
  created more than once counts in the generation of its last creation.

  The hardfork preset accounts, created before the first key block, were counted in
  the delta stat of whichever generation was synced after they were imported, or
  not at all, so the accounts differed per node. They're counted from the first
  height instead. This is skipped when the stats don't show where they were counted.

  Runs before syncing starts, so no generation adds a total stat meanwhile. A rerun
  finds the same totals.
  """

  alias AeMdw.Db.Model
  alias AeMdw.Db.RocksDbCF
  alias AeMdw.Db.State
  alias AeMdw.Db.Util, as: DbUtil
  alias AeMdw.Db.WriteMutation

  require Model

  @chunk_size 5_000
  @contract_origin_types [:contract_create_tx, :contract_call_tx, :ga_attach_tx]

  @zero_sums %{
    block_reward: 0,
    dev_reward: 0,
    contracts: 0,
    locked_in_auctions: 0,
    burned_in_auctions: 0,
    locked_in_channels: 0,
    open_channels: 0,
    active_names: 0,
    inactive_names: 0,
    active_oracles: 0,
    inactive_oracles: 0,
    active_auctions: 0
  }

  @spec run(State.t(), boolean()) :: {:ok, non_neg_integer()}
  def run(state, _from_start?) do
    contracts_rewritten = rebuild_contracts_created(state)
    deltas = delta_stat_changes()

    events =
      state
      |> count_events()
      |> Enum.group_by(fn {height, _key, _delta} -> height end, fn {_height, key, delta} ->
        {key, delta}
      end)

    change_heights = (Map.keys(deltas) ++ Map.keys(events)) |> Enum.uniq() |> Enum.sort()
    preset_accounts = preset_accounts(state)

    Model.TotalStat
    |> RocksDbCF.stream(direction: :forward)
    |> Stream.transform({change_heights, @zero_sums}, fn total_stat, {change_heights, sums} ->
      height = Model.total_stat(total_stat, :index)
      {below, change_heights} = Enum.split_while(change_heights, &(&1 < height))

      sums =
        Enum.reduce(below, sums, fn below_height, sums ->
          sums
          |> add_delta(deltas, below_height)
          |> add_events(events, below_height)
        end)

      rebuilt =
        Model.total_stat(total_stat,
          block_reward: sums.block_reward,
          dev_reward: sums.dev_reward,
          contracts: sums.contracts,
          locked_in_auctions: sums.locked_in_auctions,
          burned_in_auctions: sums.burned_in_auctions,
          locked_in_channels: sums.locked_in_channels,
          open_channels: sums.open_channels,
          active_names: sums.active_names,
          inactive_names: sums.inactive_names,
          active_oracles: sums.active_oracles,
          inactive_oracles: sums.inactive_oracles,
          active_auctions: sums.active_auctions,
          accounts:
            Model.total_stat(total_stat, :accounts) + preset_accounts_at(preset_accounts, height)
        )

      writes = if rebuilt == total_stat, do: [], else: [rebuilt]

      {writes, {change_heights, sums}}
    end)
    |> Stream.map(&WriteMutation.new(Model.TotalStat, &1))
    |> Stream.chunk_every(@chunk_size)
    |> Enum.reduce(0, fn mutations, count ->
      _state = State.commit_db(state, mutations)

      count + length(mutations)
    end)
    |> then(&{:ok, &1 + uncount_presets_delta(state, preset_accounts) + contracts_rewritten})
  end

  defp rebuild_contracts_created(state) do
    created =
      Model.RevOrigin
      |> RocksDbCF.stream(direction: :forward)
      |> Enum.reduce(%{}, fn Model.rev_origin(
                               index: {{txi, _idx} = txi_idx, tx_type},
                               pubkey: pubkey
                             ),
                             created ->
        # a contract created again has the origin of its last creation only
        with true <- tx_type in @contract_origin_types,
             {:ok, Model.origin(txi_idx: ^txi_idx)} <-
               State.get(state, Model.Origin, {tx_type, pubkey}) do
          Map.update(created, DbUtil.txi_to_gen(state, txi), 1, &(&1 + 1))
        else
          _not_a_creation -> created
        end
      end)

    Model.DeltaStat
    |> RocksDbCF.stream(direction: :forward)
    |> Stream.flat_map(fn Model.delta_stat(index: height, contracts_created: stored) = delta_stat ->
      case Map.get(created, height, 0) do
        ^stored -> []
        count -> [Model.delta_stat(delta_stat, contracts_created: count)]
      end
    end)
    |> Stream.map(&WriteMutation.new(Model.DeltaStat, &1))
    |> Stream.chunk_every(@chunk_size)
    |> Enum.reduce(0, fn mutations, count ->
      _state = State.commit_db(state, mutations)

      count + length(mutations)
    end)
  end

  # {:counted_at, height, count} | {:never, count} | nil
  defp preset_accounts(state) do
    # the genesis key block has time 0, as the presets
    case Model.KeyBlockTime |> RocksDbCF.stream_keys(:forward, nil) |> Enum.take(2) do
      [_genesis_time, first_time] -> preset_accounts(state, first_time)
      _no_mined_blocks -> nil
    end
  end

  defp preset_accounts(state, first_time) do
    presets =
      Model.AccountCreation
      |> RocksDbCF.stream(direction: :forward)
      |> Enum.count(fn Model.account_creation(creation_time: time) -> time < first_time end)

    # generation 0 may already hold them
    counted_at =
      Model.DeltaStat
      |> RocksDbCF.stream(direction: :forward)
      |> Enum.flat_map(fn Model.delta_stat(index: height, accounts: accounts) ->
        if height > 0 and accounts >= presets, do: [height], else: []
      end)

    cond do
      presets == 0 -> nil
      match?([_height], counted_at) -> {:counted_at, hd(counted_at), presets}
      counted_at == [] and missing_from_total?(state, presets) -> {:never, presets}
      true -> nil
    end
  end

  defp missing_from_total?(state, presets) do
    case State.prev(state, Model.TotalStat, nil) do
      {:ok, last_height} ->
        Model.total_stat(accounts: counted) = State.fetch!(state, Model.TotalStat, last_height)

        counted + presets == State.count_keys(state, Model.AccountCreation)

      :none ->
        false
    end
  end

  # the totals below the height that counted them lack the presets
  defp preset_accounts_at({:counted_at, counted_height, presets}, height)
       when height >= 1 and height <= counted_height,
       do: presets

  defp preset_accounts_at({:never, presets}, height) when height >= 1, do: presets
  defp preset_accounts_at(_preset_accounts, _height), do: 0

  defp uncount_presets_delta(state, {:counted_at, height, presets}) do
    delta_stat = State.fetch!(state, Model.DeltaStat, height)
    accounts = Model.delta_stat(delta_stat, :accounts)

    _state =
      State.commit_db(state, [
        WriteMutation.new(
          Model.DeltaStat,
          Model.delta_stat(delta_stat, accounts: accounts - presets)
        )
      ])

    1
  end

  defp uncount_presets_delta(_state, _preset_accounts), do: 0

  defp delta_stat_changes do
    Model.DeltaStat
    |> RocksDbCF.stream(direction: :forward)
    |> Map.new(fn Model.delta_stat(
                    index: height,
                    block_reward: block_reward,
                    dev_reward: dev_reward,
                    contracts_created: contracts_created,
                    locked_in_auctions: locked_in_auctions,
                    burned_in_auctions: burned_in_auctions,
                    locked_in_channels: locked_in_channels,
                    channels_opened: channels_opened,
                    channels_closed: channels_closed
                  ) ->
      {height,
       %{
         block_reward: block_reward,
         dev_reward: dev_reward,
         contracts: contracts_created,
         locked_in_auctions: locked_in_auctions,
         burned_in_auctions: burned_in_auctions,
         locked_in_channels: locked_in_channels,
         open_channels: channels_opened - channels_closed
       }}
    end)
  end

  defp add_delta(sums, deltas, height) do
    deltas
    |> Map.get(height, %{})
    |> Enum.reduce(sums, fn {key, delta}, sums -> Map.update!(sums, key, &(&1 + delta)) end)
  end

  defp add_events(sums, events, height) do
    events
    |> Map.get(height, [])
    |> Enum.reduce(sums, fn {key, delta}, sums -> Map.update!(sums, key, &(&1 + delta)) end)
  end

  # {height, count key, delta} of the generation that changes each count
  defp count_events(state),
    do: name_events() ++ oracle_events() ++ auction_events(state)

  defp name_events do
    previous =
      Model.PreviousName
      |> RocksDbCF.stream(direction: :forward)
      |> Enum.map(fn Model.previous_name(index: {plain_name, _active}, name: name) ->
        {plain_name, name_period(name, true)}
      end)

    inactive =
      Model.InactiveName
      |> RocksDbCF.stream(direction: :forward)
      |> Enum.map(fn Model.name(index: plain_name) = name ->
        {plain_name, name_period(name, true)}
      end)

    active =
      Model.ActiveName
      |> RocksDbCF.stream(direction: :forward)
      |> Enum.map(fn Model.name(index: plain_name) = name ->
        {plain_name, name_period(name, false)}
      end)

    (previous ++ inactive ++ active)
    |> Enum.group_by(fn {plain_name, _period} -> plain_name end, fn {_plain_name, period} ->
      period
    end)
    |> Enum.flat_map(fn {_plain_name, periods} ->
      lifecycle_events(periods, :active_names, :inactive_names)
    end)
  end

  defp name_period(Model.name(active: active, expire: expire, revoke: revoke), ended?) do
    case {ended?, revoke} do
      {false, _revoke} -> {active, nil}
      {true, {{revoke_height, _mbi}, _txi}} -> {active, revoke_height}
      {true, nil} -> {active, expire}
    end
  end

  defp oracle_events do
    active =
      Model.ActiveOracle
      |> RocksDbCF.stream(direction: :forward)
      |> Enum.flat_map(&oracle_lifecycle_events(&1, false))

    inactive =
      Model.InactiveOracle
      |> RocksDbCF.stream(direction: :forward)
      |> Enum.flat_map(&oracle_lifecycle_events(&1, true))

    active ++ inactive
  end

  # the previous records of an oracle registered again after it expired
  defp oracle_lifecycle_events(oracle, ended?) do
    [{active, expire} | previous_periods] =
      oracle
      |> Stream.unfold(fn
        nil ->
          nil

        Model.oracle(active: active, expire: expire, previous: previous) ->
          {{active, expire}, previous}
      end)
      |> Enum.to_list()

    current_period = {active, if(ended?, do: expire)}

    lifecycle_events([current_period | previous_periods], :active_oracles, :inactive_oracles)
  end

  # periods are {first height, last height | nil while in progress}; a later period takes the
  # entity back from inactive
  defp lifecycle_events(periods, active_key, inactive_key) do
    periods
    |> Enum.sort()
    |> Enum.with_index()
    |> Enum.flat_map(fn {{from, until}, index} ->
      started = [{from, active_key, 1}]
      restarted = if index > 0, do: [{from, inactive_key, -1}], else: []
      ended = if until, do: [{until, active_key, -1}, {until, inactive_key, 1}], else: []

      started ++ restarted ++ ended
    end)
  end

  # auctions run from the first bid until the name activates
  defp auction_events(state) do
    closed =
      Model.NameClaim
      |> RocksDbCF.stream_keys(:forward, nil)
      |> Stream.chunk_by(fn {plain_name, active, _txi_idx} -> {plain_name, active} end)
      |> Enum.flat_map(fn [{_plain_name, active, _txi_idx} | _claims] = claims ->
        first_txi =
          claims |> Enum.map(fn {_plain_name, _active, {txi, _idx}} -> txi end) |> Enum.min()

        case State.get(state, Model.Tx, first_txi) do
          {:ok, Model.tx(block_index: {start_height, _mbi})} when start_height < active ->
            [{start_height, :active_auctions, 1}, {active, :active_auctions, -1}]

          _not_an_auction ->
            []
        end
      end)

    open =
      Model.AuctionBid
      |> RocksDbCF.stream(direction: :forward)
      |> Enum.map(fn Model.auction_bid(start_height: start_height) ->
        {start_height, :active_auctions, 1}
      end)

    closed ++ open
  end
end
