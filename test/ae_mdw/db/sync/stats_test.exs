defmodule AeMdw.Db.Sync.StatsTest do
  use ExUnit.Case

  import Mock
  alias AeMdw.Db.StatisticsMutation
  alias AeMdw.Db.TotalStatisticsMutation
  alias AeMdw.Db.StatsMutation
  alias AeMdw.Db.Sync.Stats

  describe "micro_block_mutations/2" do
    test "when no count, it returns block counts only" do
      mutation =
        StatisticsMutation.new([
          {{{:blocks, :micro}, :day, 0}, 1},
          {{{:blocks, :all}, :day, 0}, 1},
          {{{:blocks, :micro}, :week, 0}, 1},
          {{{:blocks, :all}, :week, 0}, 1},
          {{{:blocks, :micro}, :month, 0}, 1},
          {{{:blocks, :all}, :month, 0}, 1}
        ])

      time = 2
      assert ^mutation = Stats.micro_block_mutations(time, %{})
    end

    test "when count > 0, it returns a mutation with all stats changes" do
      time1 = 0
      time2 = 31_536_000_000

      type_counts = [
        oracle_register_tx: 18,
        spend_tx: 1
      ]

      mutation1 =
        [
          StatisticsMutation.new([
            {{{:blocks, :micro}, :day, 0}, 1},
            {{{:blocks, :all}, :day, 0}, 1},
            {{{:blocks, :micro}, :week, 0}, 1},
            {{{:blocks, :all}, :week, 0}, 1},
            {{{:blocks, :micro}, :month, 0}, 1},
            {{{:blocks, :all}, :month, 0}, 1},
            {{{:transactions, :all}, :day, 0}, 19},
            {{{:transactions, :oracle_register_tx}, :day, 0}, 18},
            {{{:transactions, :spend_tx}, :day, 0}, 1},
            {{{:transactions, :all}, :week, 0}, 19},
            {{{:transactions, :oracle_register_tx}, :week, 0}, 18},
            {{{:transactions, :spend_tx}, :week, 0}, 1},
            {{{:transactions, :all}, :month, 0}, 19},
            {{{:transactions, :oracle_register_tx}, :month, 0}, 18},
            {{{:transactions, :spend_tx}, :month, 0}, 1}
          ]),
          TotalStatisticsMutation.new([
            {{{:total_transactions, :all}, :day, 0}, 19},
            {{{:total_transactions, :oracle_register_tx}, :day, 0}, 18},
            {{{:total_transactions, :spend_tx}, :day, 0}, 1}
          ])
        ]

      mutation2 =
        [
          StatisticsMutation.new([
            {{{:blocks, :micro}, :day, 365}, 1},
            {{{:blocks, :all}, :day, 365}, 1},
            {{{:blocks, :micro}, :week, 52}, 1},
            {{{:blocks, :all}, :week, 52}, 1},
            {{{:blocks, :micro}, :month, 12}, 1},
            {{{:blocks, :all}, :month, 12}, 1},
            {{{:transactions, :all}, :day, 365}, 19},
            {{{:transactions, :oracle_register_tx}, :day, 365}, 18},
            {{{:transactions, :spend_tx}, :day, 365}, 1},
            {{{:transactions, :all}, :week, 52}, 19},
            {{{:transactions, :oracle_register_tx}, :week, 52}, 18},
            {{{:transactions, :spend_tx}, :week, 52}, 1},
            {{{:transactions, :all}, :month, 12}, 19},
            {{{:transactions, :oracle_register_tx}, :month, 12}, 18},
            {{{:transactions, :spend_tx}, :month, 12}, 1}
          ]),
          TotalStatisticsMutation.new([
            {{{:total_transactions, :all}, :day, 365}, 19},
            {{{:total_transactions, :oracle_register_tx}, :day, 365}, 18},
            {{{:total_transactions, :spend_tx}, :day, 365}, 1}
          ])
        ]

      assert ^mutation1 = Stats.micro_block_mutations(time1, type_counts)
      assert ^mutation2 = Stats.micro_block_mutations(time2, type_counts)
    end
  end

  describe "key_block_mutations/6" do
    test "it returns a mutation with all the statistics changes" do
      time1 = 0
      time2 = 31_536_000_000

      with_mocks([{:aec_blocks, [:passthrough], [difficulty: fn _block -> 2 end]}]) do
        [key_block1, key_block2] =
          Enum.map([time1, time2], fn time ->
            :aec_blocks.new_key(
              1,
              <<0::256>>,
              <<1::256>>,
              <<2::256>>,
              2,
              3,
              time,
              :default,
              1,
              <<3::256>>,
              <<4::256>>
            )
          end)

        mutation1 =
          StatisticsMutation.new([
            {{{:blocks, :key}, :day, 0}, 1},
            {{{:blocks, :all}, :day, 0}, 1},
            {{:difficulty, :day, 0}, 2},
            {{:hashrate, :day, 0}, 0},
            {{{:blocks, :key}, :week, 0}, 1},
            {{{:blocks, :all}, :week, 0}, 1},
            {{:difficulty, :week, 0}, 2},
            {{:hashrate, :week, 0}, 0},
            {{{:blocks, :key}, :month, 0}, 1},
            {{{:blocks, :all}, :month, 0}, 1},
            {{:difficulty, :month, 0}, 2},
            {{:hashrate, :month, 0}, 0}
          ])

        mutation2 =
          StatisticsMutation.new([
            {{{:blocks, :key}, :day, 365}, 1},
            {{{:blocks, :all}, :day, 365}, 1},
            {{:difficulty, :day, 365}, 2},
            {{:hashrate, :day, 365}, 0},
            {{{:blocks, :key}, :week, 52}, 1},
            {{{:blocks, :all}, :week, 52}, 1},
            {{:difficulty, :week, 52}, 2},
            {{:hashrate, :week, 52}, 0},
            {{{:blocks, :key}, :month, 12}, 1},
            {{{:blocks, :all}, :month, 12}, 1},
            {{:difficulty, :month, 12}, 2},
            {{:hashrate, :month, 12}, 0}
          ])

        key_block1_mutations = Stats.key_block_mutations(1, key_block1, [], 1, 2, false)
        assert mutation1 in key_block1_mutations
        assert mutation2 in Stats.key_block_mutations(1, key_block2, [], 1, 2, false)

        assert Enum.count(key_block1_mutations) == 2

        assert Enum.filter(
                 key_block1_mutations,
                 fn
                   %StatsMutation{} -> true
                   %StatisticsMutation{} -> true
                   _otherwise -> false
                 end
               ) == key_block1_mutations
      end
    end

    test "on a hyperchain, it measures the TPS from the previous key block" do
      prev_key_block = new_key_block(1, <<0::256>>, <<0::256>>, 1_000)
      prev_kb_hash = block_hash(prev_key_block)
      micro_block1 = new_micro_block(2, prev_kb_hash, prev_kb_hash, 1, 4_000)
      micro_block2 = new_micro_block(2, block_hash(micro_block1), prev_kb_hash, 2, 7_000)
      key_block = new_key_block(2, block_hash(micro_block2), prev_kb_hash, 10_000)

      with_mocks([
        {:aec_blocks, [:passthrough], [difficulty: fn _block -> 2 end]},
        {:aec_db, [:passthrough],
         [get_header: fn ^prev_kb_hash -> :aec_blocks.to_header(prev_key_block) end]}
      ]) do
        assert [%StatsMutation{tps: 0.5}, %StatisticsMutation{}] =
                 Stats.key_block_mutations(2, key_block, [micro_block1, micro_block2], 1, 4, true)
      end
    end

    test "it measures the TPS from its own key block, without reading the node" do
      key_block = new_key_block(1, <<0::256>>, <<0::256>>, 1_000)
      kb_hash = block_hash(key_block)
      micro_block1 = new_micro_block(1, kb_hash, kb_hash, 1, 4_000)
      micro_block2 = new_micro_block(1, block_hash(micro_block1), kb_hash, 2, 7_000)

      with_mocks([
        {:aec_blocks, [:passthrough], [difficulty: fn _block -> 2 end]},
        {:aec_db, [:passthrough], [get_header: fn _hash -> :not_called end]}
      ]) do
        assert [%StatsMutation{tps: 0.5}, %StatisticsMutation{}] =
                 Stats.key_block_mutations(1, key_block, [micro_block1, micro_block2], 1, 4, true)

        assert_not_called(:aec_db.get_header(:_))
      end
    end
  end

  defp new_key_block(height, prev_hash, prev_key_hash, time) do
    :aec_blocks.new_key(
      height,
      prev_hash,
      prev_key_hash,
      <<2::256>>,
      2,
      3,
      time,
      :default,
      1,
      <<3::256>>,
      <<4::256>>
    )
  end

  defp new_micro_block(height, prev_hash, prev_key_hash, txs_count, time) do
    {:ok, aetx} =
      :aec_spend_tx.new(%{
        sender_id: :aeser_id.create(:account, <<1::256>>),
        recipient_id: :aeser_id.create(:account, <<2::256>>),
        amount: 1,
        fee: 1,
        nonce: 1,
        payload: ""
      })

    txs = List.duplicate(:aetx_sign.new(aetx, []), txs_count)

    :aec_blocks.new_micro(
      height,
      prev_hash,
      prev_key_hash,
      <<0::256>>,
      <<0::256>>,
      txs,
      time,
      :no_fraud,
      6
    )
  end

  defp block_hash(block) do
    {:ok, hash} = block |> :aec_blocks.to_header() |> :aec_headers.hash_header()
    hash
  end
end
