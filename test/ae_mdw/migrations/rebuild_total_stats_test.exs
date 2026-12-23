defmodule AeMdw.Migrations.RebuildTotalStatsTest do
  use ExUnit.Case, async: false

  alias AeMdw.Database
  alias AeMdw.Db.Model
  alias AeMdw.Db.RocksDbCF
  alias AeMdw.Db.State
  alias AeMdw.Migrations.RebuildTotalStats

  require Model

  # priv/migrations isn't compiled in the test env
  unless Code.ensure_loaded?(RebuildTotalStats) do
    Code.require_file("priv/migrations/20261120111000_rebuild_total_stats.ex")
  end

  # above any height another test writes
  @height 9_100_000
  @txi 9_100_000_000

  # {height, total supply, accounts}, as left by the migration that zeroed the other totals
  @totals [
    {@height, 100, 50},
    {@height + 1, 110, 51},
    {@height + 2, 120, 52},
    {@height + 3, 130, 53},
    {@height + 4, 140, 54}
  ]

  @fields [
    :block_reward,
    :dev_reward,
    :contracts,
    :locked_in_auctions,
    :burned_in_auctions,
    :locked_in_channels,
    :open_channels,
    :active_names,
    :inactive_names,
    :active_oracles,
    :inactive_oracles,
    :active_auctions
  ]

  setup do
    deltas = [
      Model.delta_stat(
        index: @height,
        block_reward: 10,
        dev_reward: 1,
        contracts_created: 0,
        locked_in_auctions: 5,
        burned_in_auctions: 2,
        locked_in_channels: 7,
        channels_opened: 4,
        channels_closed: 1
      ),
      # no delta stat at @height + 1
      Model.delta_stat(
        index: @height + 2,
        block_reward: 20,
        dev_reward: 2,
        contracts_created: 4,
        locked_in_auctions: -3,
        burned_in_auctions: 4,
        locked_in_channels: 0,
        channels_opened: 0,
        channels_closed: 2
      )
    ]

    totals =
      for {height, total_supply, accounts} <- @totals,
          do: Model.total_stat(index: height, total_supply: total_supply, accounts: accounts)

    names = [
      # active from the start
      {Model.ActiveName, name("n1", @height, @height + 1_000)},
      # active, then expired at @height + 2
      {Model.InactiveName, name("n2", @height, @height + 2)},
      # expired at @height + 1 and claimed again at @height + 2
      {Model.ActiveName, name("n3", @height + 2, @height + 1_000)},
      # active from @height + 1, revoked at @height + 2 before it expires
      {Model.InactiveName,
       name("n4", @height + 1, @height + 1_000, {{@height + 2, 0}, {@txi + 9, 0}})}
    ]

    previous_names = [
      Model.previous_name(index: {"n3", @height}, name: name("n3", @height, @height + 1))
    ]

    oracles = [
      {Model.ActiveOracle, oracle("o1", @height, @height + 1_000, nil)},
      # registered again after it expired at @height + 1
      {Model.InactiveOracle,
       oracle("o2", @height + 2, @height + 3, oracle("o2", @height, @height + 1, nil))}
    ]

    txs = [
      # the bid at @height of the auction that activates a1 at @height + 2
      Model.tx(index: @txi, id: <<@txi::256>>, block_index: {@height, 0}),
      # a claim without auction
      Model.tx(index: @txi + 1, id: <<@txi + 1::256>>, block_index: {@height + 1, 0}),
      Model.tx(index: @txi + 2, id: <<@txi + 2::256>>, block_index: {@height + 2, 0})
    ]

    # 3 contracts created at @height, 1 at @height + 2 and a spend at @height + 1
    rev_origins = [
      Model.rev_origin(index: {{@txi, -1}, :contract_create_tx}, pubkey: <<1::256>>),
      Model.rev_origin(index: {{@txi, 0}, :contract_call_tx}, pubkey: <<2::256>>),
      Model.rev_origin(index: {{@txi, 1}, :ga_attach_tx}, pubkey: <<3::256>>),
      Model.rev_origin(index: {{@txi + 1, -1}, :spend_tx}, pubkey: <<4::256>>),
      Model.rev_origin(index: {{@txi + 2, -1}, :contract_create_tx}, pubkey: <<5::256>>),
      # the same contract created again at @txi + 2
      Model.rev_origin(index: {{@txi + 1, 5}, :contract_create_tx}, pubkey: <<5::256>>)
    ]

    origins = [
      Model.origin(index: {:contract_create_tx, <<1::256>>}, txi_idx: {@txi, -1}),
      Model.origin(index: {:contract_call_tx, <<2::256>>}, txi_idx: {@txi, 0}),
      Model.origin(index: {:ga_attach_tx, <<3::256>>}, txi_idx: {@txi, 1}),
      Model.origin(index: {:contract_create_tx, <<5::256>>}, txi_idx: {@txi + 2, -1})
    ]

    claims = [
      Model.name_claim(index: {"a1", @height + 2, {@txi, 0}}),
      Model.name_claim(index: {"a3", @height + 1, {@txi + 1, 0}})
    ]

    # an auction in progress since @height + 1
    open_auction = Model.auction_bid(index: "a2", start_height: @height + 1)

    Enum.each(deltas, &Database.dirty_write(Model.DeltaStat, &1))
    Enum.each(totals, &Database.dirty_write(Model.TotalStat, &1))
    Enum.each(names, fn {table, name} -> Database.dirty_write(table, name) end)
    Enum.each(previous_names, &Database.dirty_write(Model.PreviousName, &1))
    Enum.each(oracles, fn {table, oracle} -> Database.dirty_write(table, oracle) end)
    Enum.each(txs, &Database.dirty_write(Model.Tx, &1))
    Enum.each(rev_origins, &Database.dirty_write(Model.RevOrigin, &1))
    Enum.each(origins, &Database.dirty_write(Model.Origin, &1))
    Enum.each(claims, &Database.dirty_write(Model.NameClaim, &1))
    Database.dirty_write(Model.AuctionBid, open_auction)

    on_exit(fn ->
      Enum.each(deltas, &Database.dirty_delete(Model.DeltaStat, Model.delta_stat(&1, :index)))

      Enum.each(@totals, fn {height, _supply, _accounts} ->
        Database.dirty_delete(Model.TotalStat, height)
      end)

      Enum.each(names, fn {table, name} ->
        Database.dirty_delete(table, Model.name(name, :index))
      end)

      Database.dirty_delete(Model.PreviousName, {"n3", @height})

      Enum.each(oracles, fn {table, oracle} ->
        Database.dirty_delete(table, Model.oracle(oracle, :index))
      end)

      Enum.each(txs, &Database.dirty_delete(Model.Tx, Model.tx(&1, :index)))

      Enum.each(
        rev_origins,
        &Database.dirty_delete(Model.RevOrigin, Model.rev_origin(&1, :index))
      )

      Enum.each(origins, &Database.dirty_delete(Model.Origin, Model.origin(&1, :index)))

      Enum.each(claims, &Database.dirty_delete(Model.NameClaim, Model.name_claim(&1, :index)))
      Database.dirty_delete(Model.AuctionBid, "a2")
    end)

    :ok
  end

  test "totals add the delta stats of the heights below them" do
    assert {:ok, count} = RebuildTotalStats.run(State.new(), false)
    # all but the first total, which has nothing below it
    assert count >= 4

    state = State.new()

    assert %{
             block_reward: 10,
             dev_reward: 1,
             contracts: 3,
             locked_in_auctions: 5,
             burned_in_auctions: 2,
             locked_in_channels: 7,
             open_channels: 3
           } = added(state, @height)

    assert %{
             block_reward: 0,
             dev_reward: 0,
             contracts: 0,
             locked_in_auctions: 0,
             burned_in_auctions: 0,
             locked_in_channels: 0,
             open_channels: 0
           } = added(state, @height + 1)

    assert %{
             block_reward: 20,
             dev_reward: 2,
             contracts: 1,
             locked_in_auctions: -3,
             burned_in_auctions: 4,
             locked_in_channels: 0,
             open_channels: -2
           } = added(state, @height + 2)
  end

  test "counts the contracts created in the delta stats from the origins" do
    assert {:ok, _count} = RebuildTotalStats.run(State.new(), false)

    state = State.new()

    created =
      for height <- [@height, @height + 2] do
        Model.delta_stat(contracts_created: created) =
          State.fetch!(state, Model.DeltaStat, height)

        created
      end

    assert [3, 1] == created
  end

  test "replays the names, oracles and auctions in progress" do
    assert {:ok, _count} = RebuildTotalStats.run(State.new(), false)

    state = State.new()

    # n1, n2 and n3 activate, as do o1 and o2 and the auction of a1
    assert %{
             active_names: 3,
             inactive_names: 0,
             active_oracles: 2,
             inactive_oracles: 0,
             active_auctions: 1
           } = added(state, @height)

    # n3 expires, n4 activates, o2 expires and the auction of a2 starts
    assert %{
             active_names: 0,
             inactive_names: 1,
             active_oracles: -1,
             inactive_oracles: 1,
             active_auctions: 1
           } = added(state, @height + 1)

    # n2 expires, n3 is claimed again, n4 is revoked, o2 is registered again and a1 activates
    assert %{
             active_names: -1,
             inactive_names: 1,
             active_oracles: 1,
             inactive_oracles: -1,
             active_auctions: -1
           } = added(state, @height + 2)

    # o2 expires again
    assert %{
             active_names: 0,
             inactive_names: 0,
             active_oracles: -1,
             inactive_oracles: 1,
             active_auctions: 0
           } = added(state, @height + 3)
  end

  test "keeps the supply and accounts" do
    assert {:ok, _count} = RebuildTotalStats.run(State.new(), false)

    state = State.new()

    for {height, total_supply, accounts} <- @totals do
      Model.total_stat(total_supply: ^total_supply, accounts: ^accounts) =
        State.fetch!(state, Model.TotalStat, height)
    end
  end

  test "a rerun finds the same totals" do
    assert {:ok, _count} = RebuildTotalStats.run(State.new(), false)

    expected = Enum.map(@totals, &stored_total/1)

    assert {:ok, 0} = RebuildTotalStats.run(State.new(), false)
    assert expected == Enum.map(@totals, &stored_total/1)
  end

  describe "preset accounts" do
    setup do
      preset_pks = for _i <- 1..3, do: :crypto.strong_rand_bytes(32)

      Database.dirty_write(Model.KeyBlockTime, Model.key_block_time(index: 0, height: 0))
      Database.dirty_write(Model.KeyBlockTime, Model.key_block_time(index: 1_000, height: 1))

      Enum.each(preset_pks, fn pk ->
        Database.dirty_write(
          Model.AccountCreation,
          Model.account_creation(index: pk, creation_time: 0)
        )
      end)

      on_exit(fn ->
        Database.dirty_delete(Model.KeyBlockTime, 0)
        Database.dirty_delete(Model.KeyBlockTime, 1_000)
        Enum.each(preset_pks, &Database.dirty_delete(Model.AccountCreation, &1))
      end)

      presets =
        Model.AccountCreation
        |> RocksDbCF.stream(direction: :forward)
        |> Enum.count(fn Model.account_creation(creation_time: time) -> time < 1_000 end)

      %{presets: presets}
    end

    test "counts them from the first height when a generation counted them", %{presets: presets} do
      # the generation synced after they were imported counted them
      write_accounts(%{
        @height => 50,
        (@height + 1) => 51,
        (@height + 2) => 52,
        (@height + 3) => 52 + presets,
        (@height + 4) => 53 + presets
      })

      write_delta_accounts(@height + 2, presets)

      # generation 0 already holds them
      Database.dirty_write(Model.DeltaStat, Model.delta_stat(index: 0, accounts: presets))
      on_exit(fn -> Database.dirty_delete(Model.DeltaStat, 0) end)

      assert {:ok, _count} = RebuildTotalStats.run(State.new(), false)

      state = State.new()

      for {height, accounts} <- [
            {@height, 50 + presets},
            {@height + 1, 51 + presets},
            {@height + 2, 52 + presets},
            {@height + 3, 52 + presets},
            {@height + 4, 53 + presets}
          ] do
        assert accounts ==
                 state |> State.fetch!(Model.TotalStat, height) |> Model.total_stat(:accounts)
      end

      assert 0 ==
               state |> State.fetch!(Model.DeltaStat, @height + 2) |> Model.delta_stat(:accounts)

      assert {:ok, 0} = RebuildTotalStats.run(State.new(), false)
    end

    test "counts them when no generation did", %{presets: presets} do
      total = State.count_keys(State.new(), Model.AccountCreation)

      write_accounts(%{
        @height => 10,
        (@height + 1) => 11,
        (@height + 2) => 12,
        (@height + 3) => 13,
        (@height + 4) => total - presets
      })

      assert {:ok, _count} = RebuildTotalStats.run(State.new(), false)

      state = State.new()

      for {height, accounts} <- [
            {@height, 10 + presets},
            {@height + 3, 13 + presets},
            {@height + 4, total}
          ] do
        assert accounts ==
                 state |> State.fetch!(Model.TotalStat, height) |> Model.total_stat(:accounts)
      end

      assert {:ok, 0} = RebuildTotalStats.run(State.new(), false)
    end
  end

  defp write_accounts(accounts_by_height) do
    Enum.each(accounts_by_height, fn {height, accounts} ->
      total_stat = State.fetch!(State.new(), Model.TotalStat, height)
      Database.dirty_write(Model.TotalStat, Model.total_stat(total_stat, accounts: accounts))
    end)
  end

  defp write_delta_accounts(height, accounts) do
    delta_stat = State.fetch!(State.new(), Model.DeltaStat, height)
    Database.dirty_write(Model.DeltaStat, Model.delta_stat(delta_stat, accounts: accounts))
  end

  defp stored_total({height, _supply, _accounts}),
    do: State.fetch!(State.new(), Model.TotalStat, height)

  # what the generation at height adds to the totals
  defp added(state, height) do
    before = totals(state, height)
    later = totals(state, height + 1)

    Map.new(@fields, fn field -> {field, later[field] - before[field]} end)
  end

  defp totals(state, height) do
    state
    |> State.fetch!(Model.TotalStat, height)
    |> Model.total_stat()
    |> Keyword.take(@fields)
    |> Map.new()
  end

  defp name(plain_name, active, expire, revoke \\ nil),
    do: Model.name(index: plain_name, active: active, expire: expire, revoke: revoke)

  defp oracle(pubkey, active, expire, previous),
    do: Model.oracle(index: pubkey, active: active, expire: expire, previous: previous)
end
