defmodule AeMdw.Db.TopMinerStatsMutationTest do
  use ExUnit.Case, async: true

  alias AeMdw.Collection
  alias AeMdw.Db.Model
  alias AeMdw.Db.State
  alias AeMdw.Db.TopMinerStatsMutation

  import AeMdw.TestUtil, only: [empty_state: 0]

  require Model

  @miner1 <<1::256>>
  @miner2 <<2::256>>
  # Thursday 2024-03-07 and Friday 2024-03-08 (day 19_789 and 19_790, week 2_827, month 650)
  @time1 1_709_769_600_000
  @time2 1_709_856_000_000

  describe "execute/2" do
    test "counts each beneficiary in the day, week and month of the block" do
      state = execute(empty_state(), [@miner1, @miner2], @time1)

      assert [
               {:day, 19_789, 1, @miner1},
               {:day, 19_789, 1, @miner2},
               {:month, 650, 1, @miner1},
               {:month, 650, 1, @miner2},
               {:week, 2_827, 1, @miner1},
               {:week, 2_827, 1, @miner2}
             ] == keys(state, Model.TopMinerStats)

      assert {:ok, Model.top_miner(count: 1)} =
               State.get(state, Model.TopMiner, {:week, 2_827, @miner2})
    end

    test "moves a miner to its new count" do
      state =
        empty_state()
        |> execute([@miner1], @time1)
        |> execute([@miner1], @time2)

      assert [
               {:day, 19_789, 1, @miner1},
               {:day, 19_790, 1, @miner1},
               {:month, 650, 2, @miner1},
               {:week, 2_827, 2, @miner1}
             ] == keys(state, Model.TopMinerStats)

      assert {:ok, Model.top_miner(count: 2)} =
               State.get(state, Model.TopMiner, {:month, 650, @miner1})
    end
  end

  defp execute(state, beneficiaries, time),
    do: beneficiaries |> TopMinerStatsMutation.new(time) |> TopMinerStatsMutation.execute(state)

  defp keys(state, table),
    do: state |> Collection.stream(table, :forward, nil, nil) |> Enum.to_list()
end
