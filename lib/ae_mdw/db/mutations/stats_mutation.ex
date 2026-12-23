defmodule AeMdw.Db.StatsMutation do
  @moduledoc """
  Inserts statistics about this generation into Model.DeltaStat table.
  """

  alias AeMdw.Collection
  alias AeMdw.Db.Model
  alias AeMdw.Blocks
  alias AeMdw.Channels
  alias AeMdw.Db.IntTransfer
  alias AeMdw.Db.Model
  alias AeMdw.Db.Name
  alias AeMdw.Db.State
  alias AeMdw.Db.Sync.Oracle
  alias AeMdw.Db.Sync.ObjectKeys
  alias AeMdw.Db.Sync.Stats, as: SyncStats
  alias AeMdw.Node
  alias AeMdw.Stats
  alias AeMdw.Txs
  alias AeMdw.Util

  require Model

  @derive AeMdw.Db.Mutation
  defstruct [:height, :key_hash, :from_txi, :next_txi, :tps, :all_cached?, :time]

  @contract_origin_types [:contract_create_tx, :contract_call_tx, :ga_attach_tx]

  @typep txi() :: Txs.txi()

  @type t() :: %__MODULE__{
          height: Blocks.height(),
          key_hash: Blocks.block_hash(),
          from_txi: txi(),
          next_txi: txi(),
          tps: Stats.tps(),
          all_cached?: boolean(),
          time: Blocks.time()
        }

  @spec new(
          Blocks.height(),
          Blocks.block_hash(),
          txi(),
          txi(),
          Stats.tps(),
          boolean(),
          Blocks.time()
        ) :: t()
  def new(height, key_hash, from_txi, next_txi, tps, all_cached?, time) do
    %__MODULE__{
      height: height,
      key_hash: key_hash,
      from_txi: from_txi,
      next_txi: next_txi,
      tps: tps,
      all_cached?: all_cached?,
      time: time
    }
  end

  @spec execute(t(), State.t()) :: State.t()
  def execute(
        %__MODULE__{
          height: height,
          key_hash: key_hash,
          from_txi: from_txi,
          next_txi: next_txi,
          tps: tps,
          all_cached?: all_cached?,
          time: time
        },
        state
      ) do
    Model.delta_stat(contracts_created: contracts_created) =
      m_delta_stat = make_delta_stat(state, height, from_txi, next_txi, all_cached?)

    # delta/transitions are only reflected on total stats at height + 1
    m_total_stat = make_total_stat(state, height + 1, m_delta_stat)

    state
    |> State.put(Model.DeltaStat, m_delta_stat)
    |> State.put(Model.TotalStat, m_total_stat)
    |> ObjectKeys.put_counted_at(height, next_txi)
    |> State.update(Model.Stat, Stats.max_tps_key(), fn
      Model.stat(payload: {max_tps, _tps_block_hash}) = stat ->
        if tps >= max_tps do
          Model.stat(stat, payload: {tps, key_hash})
        else
          stat
        end

      nil ->
        Model.stat(index: Stats.max_tps_key(), payload: {tps, key_hash})
    end)
    |> SyncStats.increment_statistics(:contracts, time, contracts_created)
  end

  #
  # Private functions
  #
  @spec make_delta_stat(State.t(), Blocks.height(), txi(), txi(), boolean()) :: Model.delta_stat()
  defp make_delta_stat(state, height, from_txi, next_txi, true = _all_cached?) do
    Model.delta_stat(
      index: height,
      auctions_started: get(state, :auctions_started, 0),
      names_activated: get(state, :names_activated, 0),
      names_expired: get(state, :names_expired, 0),
      names_revoked: get(state, :names_revoked, 0),
      oracles_registered: get(state, :oracles_registered, 0),
      oracles_expired: get(state, :oracles_expired, 0),
      contracts_created: contracts_created(state, from_txi, next_txi),
      block_reward: get(state, :block_reward, 0),
      dev_reward: get(state, :dev_reward, 0),
      locked_in_auctions: get(state, :locked_in_auctions, 0),
      burned_in_auctions: get(state, :burned_in_auctions, 0),
      channels_opened: get(state, :channels_opened, 0),
      channels_closed: get(state, :channels_closed, 0),
      locked_in_channels: get(state, :locked_in_channels, 0),
      accounts: get(state, :accounts, 0)
    )
  end

  defp make_delta_stat(state, height, from_txi, next_txi, false = _all_cached?) do
    Model.total_stat(
      active_auctions: prev_active_auctions,
      active_names: prev_active_names,
      active_oracles: prev_active_oracles,
      accounts: prev_accounts
    ) =
      state
      |> State.get(Model.TotalStat, height)
      |> case do
        {:ok, total_stat} ->
          normalize_total_stat(total_stat)

        :not_found ->
          Model.total_stat(active_auctions: 0, active_names: 0, active_oracles: 0, contracts: 0)
      end

    current_active_names = ObjectKeys.count(state, Model.ActiveName)
    current_active_auctions = State.count_keys(state, Model.AuctionExpiration)
    current_active_oracles = ObjectKeys.count(state, Model.ActiveOracle)
    channels_opened = Channels.channels_opened_count(state, from_txi, next_txi)
    channels_closed = Channels.channels_closed_count(state, from_txi, next_txi)

    {height_revoked_names, height_expired_names} =
      state
      |> Name.list_inactivated_at(height)
      |> Enum.map(fn plain_name -> State.fetch!(state, Model.InactiveName, plain_name) end)
      |> Enum.split_with(fn Model.name(revoke: revoke) ->
        if revoke do
          {{kbi, _mbi}, _txi} = revoke
          kbi == height
        else
          false
        end
      end)

    oracles_expired_count =
      state
      |> Oracle.list_expired_at(height)
      |> Enum.count()

    current_block_reward = IntTransfer.read_block_reward(state, height)
    current_dev_reward = IntTransfer.read_dev_reward(state, height)

    burned_in_auctions = height_int_amount(state, height, :lock_name)
    spent_in_auctions = height_int_amount(state, height, :spend_name)
    refund_in_auctions = height_int_amount(state, height, :refund_name)
    locked_in_auctions = spent_in_auctions - refund_in_auctions
    locked_in_channels = height_int_amount(state, height, :lock_channel)

    current_accounts = ObjectKeys.count(state, Model.AccountCreation)

    Model.delta_stat(
      index: height,
      auctions_started: max(0, current_active_auctions - prev_active_auctions),
      names_activated: max(0, current_active_names - prev_active_names),
      names_expired: length(height_expired_names),
      names_revoked: length(height_revoked_names),
      oracles_registered: max(0, current_active_oracles - prev_active_oracles),
      oracles_expired: oracles_expired_count,
      contracts_created: contracts_created(state, from_txi, next_txi),
      block_reward: current_block_reward,
      dev_reward: current_dev_reward,
      locked_in_auctions: locked_in_auctions,
      burned_in_auctions: burned_in_auctions,
      channels_opened: channels_opened,
      channels_closed: channels_closed,
      locked_in_channels: locked_in_channels,
      accounts: max(0, current_accounts - prev_accounts)
    )
  end

  # counted from the origins, as they don't depend on how the generation was synced
  defp contracts_created(state, from_txi, next_txi) do
    key_boundary = {{{from_txi, -1}, -1}, {{next_txi - 1, Util.max_int()}, nil}}

    state
    |> Collection.stream(Model.RevOrigin, :forward, key_boundary, nil)
    |> Enum.count(fn {txi_idx, tx_type} = rev_origin_key ->
      with true <- tx_type in @contract_origin_types,
           Model.rev_origin(pubkey: pubkey) <-
             State.fetch!(state, Model.RevOrigin, rev_origin_key),
           {:ok, Model.origin(txi_idx: ^txi_idx)} <-
             State.get(state, Model.Origin, {tx_type, pubkey}) do
        true
      else
        _not_a_creation -> false
      end
    end)
  end

  @spec make_total_stat(State.t(), Blocks.height(), Model.delta_stat()) :: Model.total_stat()
  defp make_total_stat(
         state,
         height,
         Model.delta_stat(
           auctions_started: auctions_started,
           contracts_created: contracts_created,
           block_reward: inc_block_reward,
           dev_reward: inc_dev_reward,
           locked_in_auctions: locked_in_auctions,
           burned_in_auctions: burned_in_auctions,
           channels_opened: channels_opened,
           channels_closed: channels_closed,
           locked_in_channels: locked_in_channels,
           accounts: accounts
         )
       ) do
    Model.total_stat(
      block_reward: prev_block_reward,
      dev_reward: prev_dev_reward,
      total_supply: prev_total_supply,
      active_auctions: prev_active_auctions,
      contracts: prev_contracts,
      locked_in_auctions: prev_locked_in_auctions,
      burned_in_auctions: prev_burned_in_acutions,
      open_channels: prev_open_channels,
      locked_in_channels: prev_locked_in_channels,
      accounts: prev_accounts
    ) = fetch_total_stat(state, height - 1)

    token_supply_delta = Node.token_supply_delta(height - 1)
    auctions_expired = get(state, :auctions_expired, 0)

    Model.total_stat(
      index: height,
      block_reward: prev_block_reward + inc_block_reward,
      dev_reward: prev_dev_reward + inc_dev_reward,
      total_supply: prev_total_supply + token_supply_delta + inc_block_reward + inc_dev_reward,
      active_auctions: max(0, prev_active_auctions + auctions_started - auctions_expired),
      active_names: ObjectKeys.count(state, Model.ActiveName),
      inactive_names: ObjectKeys.count(state, Model.InactiveName),
      active_oracles: ObjectKeys.count(state, Model.ActiveOracle),
      inactive_oracles: ObjectKeys.count(state, Model.InactiveOracle),
      contracts: prev_contracts + contracts_created,
      locked_in_auctions: prev_locked_in_auctions + locked_in_auctions,
      burned_in_auctions: prev_burned_in_acutions + burned_in_auctions,
      open_channels: prev_open_channels + channels_opened - channels_closed,
      locked_in_channels: prev_locked_in_channels + locked_in_channels,
      accounts: prev_accounts + accounts
    )
  end

  defp get(state, stat_sync_key, default), do: State.get_stat(state, stat_sync_key, default)

  defp fetch_total_stat(_state, height) when height == 0 or height == 1 do
    Model.total_stat()
  end

  defp fetch_total_stat(state, height) do
    state
    |> State.fetch!(Model.TotalStat, height)
    |> normalize_total_stat()
  end

  # Upgrades a pre-migration TotalStat record (15 elements, no `accounts` field)
  # to the current schema by appending accounts=0 at position 16.
  defp normalize_total_stat(record) when tuple_size(record) == 15,
    do: Tuple.insert_at(record, 15, 0)

  defp normalize_total_stat(record), do: record

  defp height_int_amount(state, height, kind) do
    kind_str = "fee_#{kind}"

    state
    |> Collection.stream(Model.KindIntTransferTx, {kind_str, {height, -1}, Util.min_bin(), nil})
    |> Stream.take_while(&match?({^kind_str, {^height, _mbi}, _address, _ref_txi}, &1))
    |> Stream.map(fn {kind_str, block_index, address, ref_txi} ->
      {block_index, kind_str, address, ref_txi}
    end)
    |> Stream.map(&State.fetch!(state, Model.IntTransferTx, &1))
    |> Enum.reduce(0, fn Model.int_transfer_tx(amount: amount), amount_acc ->
      amount_acc + amount
    end)
  end
end
