defmodule AeMdw.Db.IntTransferTest do
  use ExUnit.Case

  alias AeMdw.Collection
  alias AeMdw.Db.IntTransfer
  alias AeMdw.Db.Model
  alias AeMdw.Db.Mutation
  alias AeMdw.Db.State
  alias AeMdw.Validate

  import AeMdw.TestUtil, only: [empty_state: 0]
  import Mock

  require Model

  @miner1 <<1::256>>
  @miner2 <<2::256>>
  @fees 1_000_000

  describe "block_rewards_mutations/1" do
    test "pays the miners of the blocks a reward delay back, minus the dev reward" do
      height = 500_000
      dev_pk = Validate.id!("ak_2KAcA2Pp1nrR8Wkt3FtCkReGzAi8vJ9Snxa4PcmrthVx8AhPe8")
      # mainnet: miner1 gets 40% of the fees, miner2 the 107 AE coinbase at height - 180 and
      # 60% of the fees, each minus the 10.9% dev reward
      miner1_reward = 356_400
      miner2_reward = 95_337_000_000_000_534_600
      dev_reward = 11_663_000_000_000_109_000

      state = execute_block_rewards(height)

      assert [
               {"reward_block", @miner1, ^miner1_reward},
               {"reward_block", @miner2, ^miner2_reward},
               {"reward_dev", ^dev_pk, ^dev_reward}
             ] = transfers(state, height)

      assert miner1_reward + miner2_reward == IntTransfer.read_block_reward(state, height)
      assert dev_reward == IntTransfer.read_dev_reward(state, height)
      assert miner1_reward + miner2_reward == State.get_stat(state, :block_reward, 0)
      assert dev_reward == State.get_stat(state, :dev_reward, 0)

      assert State.exists?(
               state,
               Model.TargetKindIntTransferTx,
               {dev_pk, "reward_dev", {height, -1}, -1}
             )

      assert {:ok, Model.miner(total_reward: ^miner1_reward)} =
               State.get(state, Model.Miner, @miner1)

      assert {:ok, Model.miner(total_reward: ^miner2_reward)} =
               State.get(state, Model.Miner, @miner2)

      refute State.exists?(state, Model.Miner, dev_pk)
    end

    test "pays the whole reward to the miners from Ceres on" do
      height = 1_000_000

      state = execute_block_rewards(height)

      # mainnet coinbase at height - 180: 52 AE
      assert [
               {"reward_block", @miner1, 400_000},
               {"reward_block", @miner2, 52_000_000_000_000_600_000}
             ] == transfers(state, height)
    end
  end

  # Runs the node's grant_fees on key blocks mined by @miner1 at height - delay - 1 and
  # @miner2 at height - delay, with @fees collected in the generation of the latter.
  defp execute_block_rewards(height) do
    delay = :aec_governance.beneficiary_reward_delay()
    other = <<3::256>>

    {[_kb1, {hash2, _h2}, {hash3, _h3}, {hash4, _h4} = newest] = headers, _prev_hash} =
      [{-1, @miner1}, {0, @miner2}, {1, other}, {2, other}]
      |> Enum.map_reduce(<<0::256>>, fn {offset, beneficiary}, prev_key_hash ->
        header =
          (height - delay + offset)
          |> key_block(prev_key_hash, beneficiary)
          |> :aec_blocks.to_header()

        {:ok, hash} = :aec_headers.hash_header(header)

        {{hash, header}, hash}
      end)

    headers_by_hash = Map.new(headers)
    newest_height = height - delay + 2

    with_mocks [
      {:aec_db, [:passthrough],
       find_key_headers_and_hash_at_height: fn ^newest_height -> [newest] end,
       find_header: fn hash -> {:value, Map.fetch!(headers_by_hash, hash)} end,
       find_block_fees: fn ^hash2 -> {:value, @fees} end,
       find_block_fraud_status: fn hash when hash in [hash3, hash4] -> {:value, false} end}
    ] do
      height
      |> key_block(<<0::256>>, other)
      |> IntTransfer.block_rewards_mutations()
      |> Enum.reduce(empty_state(), &Mutation.execute/2)
    end
  end

  defp key_block(height, prev_key_hash, beneficiary) do
    :aec_blocks.new_key(
      height,
      prev_key_hash,
      prev_key_hash,
      <<0::256>>,
      :aec_consensus_bitcoin_ng.default_target(),
      0,
      1_000,
      :default,
      :aec_hard_forks.protocol_effective_at_height(height),
      beneficiary,
      beneficiary
    )
  end

  defp transfers(state, height) do
    state
    |> Collection.stream(Model.IntTransferTx, :forward, nil, nil)
    |> Enum.map(fn {{^height, -1}, kind, target_pk, -1} = key ->
      Model.int_transfer_tx(amount: amount) = State.fetch!(state, Model.IntTransferTx, key)

      {kind, target_pk, amount}
    end)
  end
end
