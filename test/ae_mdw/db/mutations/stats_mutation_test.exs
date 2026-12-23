defmodule AeMdw.Db.StatsMutationTest do
  use ExUnit.Case, async: false

  alias AeMdw.Collection
  alias AeMdw.Db.MemStore
  alias AeMdw.Db.Model
  alias AeMdw.Db.NullStore
  alias AeMdw.Db.Store
  alias AeMdw.Db.State
  alias AeMdw.Db.StatsMutation
  alias AeMdw.Db.Sync.ObjectKeys

  require Model

  import Mock

  @initial_token_offer AeMdw.Node.token_supply_delta(0)

  describe "new_mutation/2 with all_cached? = false" do
    test "on 1st block reward" do
      height = 300
      key_hash = <<123::256>>

      prev_delta_stat = Model.delta_stat(index: height - 1)

      prev_total_stat =
        Model.total_stat(
          index: height,
          block_reward: 0,
          total_supply: @initial_token_offer
        )

      dev_reward = 1_001
      block_reward = 1_002

      state =
        NullStore.new()
        |> MemStore.new()
        |> State.new()
        |> State.put(Model.DeltaStat, prev_delta_stat)
        |> State.put(Model.TotalStat, prev_total_stat)
        |> State.put(
          Model.IntTransferTx,
          Model.int_transfer_tx(
            index: {{height, -1}, "reward_dev", <<0::256>>, -1},
            amount: dev_reward
          )
        )
        |> State.put(
          Model.IntTransferTx,
          Model.int_transfer_tx(
            index: {{height, -1}, "reward_block", <<0::256>>, -1},
            amount: block_reward
          )
        )

      with_mocks [
        {:aec_db, [:passthrough], [get_block: fn ^key_hash -> :block end]},
        {:aec_blocks, [:passthrough], [time_in_msecs: fn :block -> 123 end]}
      ] do
        state =
          StatsMutation.execute(StatsMutation.new(height, key_hash, 0, 0, 0, false, 123), state)

        {:ok, m_delta_stat} = State.get(state, Model.DeltaStat, height)
        {:ok, m_total_stat} = State.get(state, Model.TotalStat, height + 1)

        state
        |> Collection.stream(
          Model.Statistic,
          :backward,
          nil,
          nil
        )
        |> tap(fn statistics ->
          assert Enum.count(statistics) == 3
        end)
        |> Enum.map(fn statistic ->
          assert {:ok, Model.statistic(count: 0)} =
                   State.get(state, Model.Statistic, statistic)
        end)

        assert Model.delta_stat(m_delta_stat, :dev_reward) == dev_reward
        assert Model.delta_stat(m_delta_stat, :block_reward) == block_reward

        assert Model.total_stat(m_total_stat, :dev_reward) == dev_reward
        assert Model.total_stat(m_total_stat, :block_reward) == block_reward

        assert Model.total_stat(m_total_stat, :total_supply) ==
                 @initial_token_offer + block_reward + dev_reward
      end
    end
  end

  describe "new_mutation/2 with all_cached? = true" do
    test "on 1st block reward" do
      height = 300
      key_hash = <<height::256>>

      prev_delta_stat = Model.delta_stat(index: height - 1, block_reward: 0)

      prev_total_stat =
        Model.total_stat(
          index: height,
          total_supply: @initial_token_offer
        )

      dev_reward = 1_001
      block_reward = 1_002

      state =
        NullStore.new()
        |> MemStore.new()
        |> State.new()
        |> State.put(Model.DeltaStat, prev_delta_stat)
        |> State.put(Model.TotalStat, prev_total_stat)
        |> State.inc_stat(:dev_reward, dev_reward)
        |> State.inc_stat(:block_reward, block_reward)

      with_mocks [
        {:aec_db, [:passthrough], [get_block: fn ^key_hash -> :block end]},
        {:aec_blocks, [:passthrough], [time_in_msecs: fn :block -> 123 end]}
      ] do
        state =
          StatsMutation.execute(StatsMutation.new(height, key_hash, 0, 0, 0, true, 123), state)

        {:ok, m_delta_stat} = State.get(state, Model.DeltaStat, height)
        {:ok, m_total_stat} = State.get(state, Model.TotalStat, height + 1)

        state
        |> Collection.stream(
          Model.Statistic,
          :backward,
          nil,
          nil
        )
        |> tap(fn statistics ->
          assert Enum.count(statistics) == 3
        end)
        |> Enum.map(fn statistic ->
          assert {:ok, Model.statistic(count: 0)} =
                   State.get(state, Model.Statistic, statistic)
        end)

        assert Model.delta_stat(m_delta_stat, :dev_reward) == dev_reward
        assert Model.delta_stat(m_delta_stat, :block_reward) == block_reward

        assert Model.total_stat(m_total_stat, :dev_reward) == dev_reward
        assert Model.total_stat(m_total_stat, :block_reward) == block_reward

        assert Model.total_stat(m_total_stat, :total_supply) ==
                 @initial_token_offer + block_reward + dev_reward
      end
    end
  end

  describe "execute/2" do
    test "with all_cached? = false, computes stat counting state keys" do
      height = 100
      key_hash = <<height::256>>
      mutation = StatsMutation.new(height, key_hash, 1_000, 1_010, 0, false, 123)

      state =
        NullStore.new()
        |> MemStore.new()
        |> Store.put(
          Model.TotalStat,
          Model.total_stat(
            index: height,
            active_auctions: 1,
            active_names: 1,
            inactive_names: 1,
            active_oracles: 1,
            inactive_oracles: 1,
            contracts: 1
          )
        )
        |> then(fn store ->
          Enum.reduce(1..7, store, fn i, store ->
            Store.put(
              store,
              Model.InactiveOracle,
              Model.oracle(index: <<i::256>>)
            )
          end)
        end)
        |> Store.put(
          Model.InactiveOracleExpiration,
          Model.expiration(index: {height - 1, <<7::256>>})
        )
        |> then(fn store ->
          Enum.reduce(2..7, store, fn i, store ->
            Store.put(
              store,
              Model.InactiveOracleExpiration,
              Model.expiration(index: {height, <<i::256>>})
            )
          end)
        end)
        |> then(fn store ->
          Enum.reduce(1..6, store, fn _i, store ->
            Store.put(
              store,
              Model.ActiveOracle,
              Model.oracle(index: :crypto.strong_rand_bytes(32))
            )
          end)
        end)
        |> then(fn store ->
          Enum.reduce(1..5, store, fn i, store ->
            Store.put(store, Model.ActiveName, Model.name(index: "name#{i}-active.chain"))
          end)
        end)
        |> then(fn store ->
          Enum.reduce(1..5, store, fn i, store ->
            Store.put(
              store,
              Model.ActiveNameExpiration,
              Model.expiration(index: {height + 50, "name#{i}-active.chain"})
            )
          end)
        end)
        |> Store.put(
          Model.InactiveName,
          Model.name(index: "name1-prev-expired.chain", expire: {{height - 11, 0}, -1})
        )
        |> Store.put(
          Model.InactiveName,
          Model.name(index: "name2-expired.chain", expire: {{height, 0}, -1})
        )
        |> Store.put(
          Model.InactiveName,
          Model.name(index: "name3-expired.chain", expire: {{height, 0}, -1})
        )
        |> Store.put(
          Model.InactiveName,
          Model.name(index: "name4-revoked.chain", revoke: {{height, 0}, 1_001})
        )
        |> Store.put(
          Model.InactiveNameExpiration,
          Model.expiration(index: {height - 11, "name1-prev-expired.chain"})
        )
        |> Store.put(
          Model.InactiveNameExpiration,
          Model.expiration(index: {height, "name2-expired.chain"})
        )
        |> Store.put(
          Model.InactiveNameExpiration,
          Model.expiration(index: {height, "name3-expired.chain"})
        )
        |> Store.put(
          Model.InactiveNameExpiration,
          Model.expiration(index: {height, "name4-revoked.chain"})
        )
        |> Store.put(
          Model.AuctionExpiration,
          Model.expiration(index: {height - 10, "auction1.chain"})
        )
        |> Store.put(
          Model.AuctionExpiration,
          Model.expiration(index: {height + 100, "auction2.chain"})
        )
        |> Store.put(
          Model.AuctionExpiration,
          Model.expiration(index: {height + 100, "auction3.chain"})
        )
        |> Store.put(
          Model.RevOrigin,
          Model.rev_origin(index: {{1_002, -1}, :contract_create_tx}, pubkey: <<1::256>>)
        )
        |> Store.put(
          Model.Origin,
          Model.origin(index: {:contract_create_tx, <<1::256>>}, txi_idx: {1_002, -1})
        )
        |> Store.put(
          Model.RevOrigin,
          Model.rev_origin(index: {{1_003, -1}, :spend_tx}, pubkey: <<2::256>>)
        )
        |> Store.put(
          Model.RevOrigin,
          Model.rev_origin(index: {{1_020, -1}, :contract_create_tx}, pubkey: <<3::256>>)
        )
        |> Store.put(
          Model.Origin,
          Model.origin(index: {:contract_create_tx, <<3::256>>}, txi_idx: {1_020, -1})
        )
        # created again later, so the origin points to that creation
        |> Store.put(
          Model.RevOrigin,
          Model.rev_origin(index: {{1_004, -1}, :contract_create_tx}, pubkey: <<4::256>>)
        )
        |> Store.put(
          Model.Origin,
          Model.origin(index: {:contract_create_tx, <<4::256>>}, txi_idx: {1_030, -1})
        )
        |> State.new()
        |> ObjectKeys.recount_if_stale()

      expected_delta =
        Model.delta_stat(
          index: height,
          auctions_started: 2,
          names_activated: 5 - 1,
          names_expired: 2,
          names_revoked: 1,
          oracles_registered: 6 - 1,
          oracles_expired: 7 - 1,
          contracts_created: 1
        )

      expected_total =
        Model.total_stat(
          index: height + 1,
          active_auctions: 2 + 1,
          inactive_oracles: 7,
          active_oracles: 6,
          active_names: 5,
          inactive_names: 4,
          contracts: 2
        )

      with_mocks [
        {:aec_db, [:passthrough], [get_block: fn ^key_hash -> :block end]},
        {:aec_blocks, [:passthrough], [time_in_msecs: fn :block -> 123 end]}
      ] do
        state = StatsMutation.execute(mutation, state)

        state
        |> Collection.stream(
          Model.Statistic,
          :backward,
          nil,
          nil
        )
        |> tap(fn statistics ->
          assert Enum.count(statistics) == 3
        end)
        |> Enum.map(fn statistic ->
          assert {:ok, Model.statistic(count: 1)} =
                   State.get(state, Model.Statistic, statistic)
        end)

        assert ^expected_delta = State.fetch!(state, Model.DeltaStat, height)
        assert ^expected_total = State.fetch!(state, Model.TotalStat, height + 1)
      end
    end

    test "with all_cached? = false, accounts delta equals new AccountCreation keys minus previous total" do
      height = 150
      key_hash = <<height::256>>
      mutation = StatsMutation.new(height, key_hash, 0, 0, 0, false, 123)

      # Seed 3 AccountCreation records so the accounts count is 3.
      # TotalStat for the previous block already has accounts: 1, so delta = 3 - 1 = 2.
      state =
        NullStore.new()
        |> MemStore.new()
        |> State.new()
        |> State.put(Model.DeltaStat, Model.delta_stat(index: height - 1))
        |> State.put(Model.TotalStat, Model.total_stat(index: height, accounts: 1))
        |> State.put(Model.TotalStat, Model.total_stat(index: height - 1, accounts: 1))
        |> ObjectKeys.put(
          Model.AccountCreation,
          Model.account_creation(index: <<1::256>>, creation_time: 1)
        )
        |> ObjectKeys.put(
          Model.AccountCreation,
          Model.account_creation(index: <<2::256>>, creation_time: 2)
        )
        |> ObjectKeys.put(
          Model.AccountCreation,
          Model.account_creation(index: <<3::256>>, creation_time: 3)
        )

      with_mocks [
        {:aec_db, [:passthrough], [get_block: fn ^key_hash -> :block end]},
        {:aec_blocks, [:passthrough], [time_in_msecs: fn :block -> 123 end]}
      ] do
        state = StatsMutation.execute(mutation, state)

        m_delta = State.fetch!(state, Model.DeltaStat, height)
        m_total = State.fetch!(state, Model.TotalStat, height + 1)

        assert Model.delta_stat(m_delta, :accounts) == 2
        assert Model.total_stat(m_total, :accounts) == 1 + 2
      end
    end

    test "with all_cached? = false, uses the kept counts instead of counting the tables" do
      height = 160
      key_hash = <<height::256>>
      mutation = StatsMutation.new(height, key_hash, 0, 0, 0, false, 123)

      state =
        NullStore.new()
        |> MemStore.new()
        |> State.new()
        |> State.put(
          Model.TotalStat,
          Model.total_stat(index: height, active_names: 1, active_oracles: 1, accounts: 1)
        )
        |> ObjectKeys.put(Model.ActiveName, Model.name(index: "a1.chain"))
        |> ObjectKeys.put(Model.ActiveName, Model.name(index: "a2.chain"))
        |> ObjectKeys.put(Model.ActiveOracle, Model.oracle(index: <<1::256>>))
        |> ObjectKeys.put(Model.ActiveOracle, Model.oracle(index: <<2::256>>))
        |> ObjectKeys.put(Model.AccountCreation, Model.account_creation(index: <<1::256>>))
        |> ObjectKeys.put(Model.AccountCreation, Model.account_creation(index: <<2::256>>))
        # not counted, so a scan of the tables would give other deltas
        |> State.put(Model.ActiveName, Model.name(index: "a3.chain"))
        |> State.put(Model.ActiveOracle, Model.oracle(index: <<3::256>>))
        |> State.put(Model.AccountCreation, Model.account_creation(index: <<3::256>>))

      with_mocks [
        {:aec_db, [:passthrough], [get_block: fn ^key_hash -> :block end]},
        {:aec_blocks, [:passthrough], [time_in_msecs: fn :block -> 123 end]}
      ] do
        state = StatsMutation.execute(mutation, state)

        assert Model.delta_stat(names_activated: 1, oracles_registered: 1, accounts: 1) =
                 State.fetch!(state, Model.DeltaStat, height)
      end
    end

    test "with all_cached? = true, it increments oracles and names total stats based on keys" do
      height = 200
      key_hash = <<height::256>>

      state =
        NullStore.new()
        |> MemStore.new()
        |> State.new()
        |> State.put(Model.DeltaStat, Model.delta_stat(index: height - 1))
        |> State.put(Model.TotalStat, Model.total_stat(index: height))
        |> State.inc_stat(:oracles_expired, 6)
        |> State.inc_stat(:oracles_registered, 5)
        |> State.inc_stat(:names_activated, 4)
        |> State.inc_stat(:names_expired, 2)
        |> State.inc_stat(:names_revoked)
        |> State.put(
          Model.RevOrigin,
          Model.rev_origin(index: {{5, 2}, :contract_call_tx}, pubkey: <<1::256>>)
        )
        |> State.put(
          Model.Origin,
          Model.origin(index: {:contract_call_tx, <<1::256>>}, txi_idx: {5, 2})
        )
        |> State.put(Model.Tx, Model.tx(index: 5))
        |> ObjectKeys.put(Model.ActiveName, Model.name(index: "a1.chain"))
        |> ObjectKeys.put(Model.ActiveName, Model.name(index: "a2.chain"))
        |> ObjectKeys.put(Model.InactiveOracle, Model.oracle(index: <<1::256>>))

      mutation = StatsMutation.new(height, key_hash, 5, 6, 0, true, 123)

      expected_delta =
        Model.delta_stat(
          index: height,
          auctions_started: 0,
          names_activated: 4,
          names_expired: 2,
          names_revoked: 1,
          oracles_registered: 5,
          oracles_expired: 6,
          contracts_created: 1
        )

      expected_total =
        Model.total_stat(
          index: height + 1,
          contracts: 1,
          inactive_oracles: 1,
          active_oracles: 0,
          active_names: 2,
          inactive_names: 0
        )

      with_mocks [
        {:aec_db, [:passthrough], [get_block: fn ^key_hash -> :block end]},
        {:aec_blocks, [:passthrough], [time_in_msecs: fn :block -> 123 end]}
      ] do
        state = StatsMutation.execute(mutation, state)

        state
        |> Collection.stream(
          Model.Statistic,
          :backward,
          nil,
          nil
        )
        |> tap(fn statistics ->
          assert Enum.count(statistics) == 3
        end)
        |> Enum.map(fn statistic ->
          assert {:ok, Model.statistic(count: 1)} =
                   State.get(state, Model.Statistic, statistic)
        end)

        assert expected_delta == State.fetch!(state, Model.DeltaStat, height)
        assert expected_total == State.fetch!(state, Model.TotalStat, height + 1)

        # the generation is marked as counted, so no recount picks up this row
        assert 2 ==
                 state
                 |> State.put(Model.ActiveName, Model.name(index: "uncounted.chain"))
                 |> ObjectKeys.recount_if_stale()
                 |> ObjectKeys.count(Model.ActiveName)
      end
    end

    test "with all_cached? = true, accounts delta uses inc_stat counter and accumulates into total" do
      height = 250
      key_hash = <<height::256>>

      state =
        NullStore.new()
        |> MemStore.new()
        |> State.new()
        |> State.put(Model.DeltaStat, Model.delta_stat(index: height - 1))
        |> State.put(Model.TotalStat, Model.total_stat(index: height, accounts: 5))
        |> State.put(Model.TotalStat, Model.total_stat(index: height - 1, accounts: 5))
        |> State.inc_stat(:accounts, 3)

      mutation = StatsMutation.new(height, key_hash, 0, 0, 0, true, 123)

      with_mocks [
        {:aec_db, [:passthrough], [get_block: fn ^key_hash -> :block end]},
        {:aec_blocks, [:passthrough], [time_in_msecs: fn :block -> 123 end]}
      ] do
        state = StatsMutation.execute(mutation, state)

        m_delta = State.fetch!(state, Model.DeltaStat, height)
        m_total = State.fetch!(state, Model.TotalStat, height + 1)

        assert Model.delta_stat(m_delta, :accounts) == 3
        assert Model.total_stat(m_total, :accounts) == 5 + 3
      end
    end
  end
end
