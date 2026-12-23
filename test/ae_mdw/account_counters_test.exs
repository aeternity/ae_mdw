defmodule AeMdw.AccountCountersTest do
  use ExUnit.Case, async: true

  alias AeMdw.AccountCounters
  alias AeMdw.Activities
  alias AeMdw.Db.Model
  alias AeMdw.Db.State
  alias AeMdw.Db.WriteMutation

  import AeMdw.TestUtil, only: [empty_state: 0]

  require Model

  @account_pk <<1::256>>
  @other_pk <<2::256>>
  @contract_pk <<3::256>>
  @oracle_pk <<4::256>>
  @created_pk <<5::256>>

  # txi 0 in generation 10, txi 1 and 2 in generation 11, txi 3 in generation 12 without the
  # account, and txi 4 in generation 12
  defp state do
    empty_state()
    |> put_blocks(Enum.map(0..10, &{&1, 0}) ++ [{11, 1}, {12, 3}])
    |> put_txs([{0, 10}, {1, 11}, {2, 11}, {3, 12}, {4, 12}])
    |> put_fields([
      {0, @account_pk},
      {1, @account_pk},
      {2, @account_pk},
      {3, @other_pk},
      {4, @account_pk}
    ])
    # a block reward of generation 11
    |> State.put(
      Model.TargetKindIntTransferTx,
      Model.target_kind_int_transfer_tx(index: {@account_pk, "reward_block", {11, -1}, -1})
    )
  end

  describe "Activities.count_activities/3" do
    test "counts what the account activities list has, split by generations" do
      state = state()

      assert 5 == Activities.count_activities(state, @account_pk, nil)
      assert 0 == Activities.count_activities(state, @other_pk, {:gen, 10..11//1})
      assert 1 == Activities.count_activities(state, @other_pk, {:gen, 12..12//1})
      assert 1 == Activities.count_activities(state, @account_pk, {:gen, 10..10//1})
      assert 3 == Activities.count_activities(state, @account_pk, {:gen, 11..11//1})
      assert 1 == Activities.count_activities(state, @account_pk, {:gen, 12..12//1})

      assert 5 ==
               [10..10, 11..11, 12..12]
               |> Enum.map(&Activities.count_activities(state, @account_pk, {:gen, &1}))
               |> Enum.sum()
    end
  end

  describe "activities_count/2" do
    test "counts everything when nothing is stored" do
      assert 5 == AccountCounters.activities_count(state(), @account_pk)
      assert 0 == AccountCounters.activities_count(state(), @created_pk)
    end

    test "adds the activities after the stored generation to the stored count" do
      state =
        State.put(
          state(),
          Model.ActivitiesCount,
          Model.activities_count(index: @account_pk, count: 4, height: 11)
        )

      assert 5 == AccountCounters.activities_count(state, @account_pk)

      state =
        State.put(
          state,
          Model.ActivitiesCount,
          Model.activities_count(index: @account_pk, count: 5, height: 12)
        )

      assert 5 == AccountCounters.activities_count(state, @account_pk)
    end

    test "is nil when there are too many activities to count on request" do
      assert nil == AccountCounters.activities_count(state(), @account_pk, 4)
      assert 5 == AccountCounters.activities_count(state(), @account_pk, 5)

      state =
        State.put(
          state(),
          Model.ActivitiesCount,
          Model.activities_count(index: @account_pk, count: 4, height: 11)
        )

      assert 5 == AccountCounters.activities_count(state, @account_pk, 1)
    end
  end

  describe "count_delta/6" do
    test "counts the same by generation ranges as in one go" do
      state = state()

      assert 5 == AccountCounters.count_delta(state, @account_pk, 0, 12)
      assert 5 == AccountCounters.count_delta(state, @account_pk, 0, 12, 1, 1)
      assert 5 == AccountCounters.count_delta(state, @account_pk, 0, 12, 1, 5)
      assert 4 == AccountCounters.count_delta(state, @account_pk, 0, 11, 1, 2)
      assert 0 == AccountCounters.count_delta(state, @created_pk, 0, 12, 1, 1)
    end
  end

  describe "activities_count_mutation/3" do
    test "stores the count up to the generation" do
      assert %WriteMutation{} =
               mutation = AccountCounters.activities_count_mutation(state(), @account_pk, 11)

      state = WriteMutation.execute(mutation, state())

      assert {:ok, Model.activities_count(count: 4, height: 11)} =
               State.get(state, Model.ActivitiesCount, @account_pk)

      # the next run counts only the generations after it
      assert %WriteMutation{} =
               next = AccountCounters.activities_count_mutation(state, @account_pk, 12)

      state = WriteMutation.execute(next, state)

      assert {:ok, Model.activities_count(count: 5, height: 12)} =
               State.get(state, Model.ActivitiesCount, @account_pk)

      assert nil == AccountCounters.activities_count_mutation(state, @account_pk, 12)
      assert nil == AccountCounters.activities_count_mutation(state, @account_pk, 11)
    end

    test "stores a zero count for an id without activities" do
      assert %WriteMutation{} =
               mutation = AccountCounters.activities_count_mutation(state(), @created_pk, 12)

      state = WriteMutation.execute(mutation, state())

      assert {:ok, Model.activities_count(count: 0, height: 12)} =
               State.get(state, Model.ActivitiesCount, @created_pk)
    end
  end

  describe "tracked_ids/1" do
    test "has the accounts, contracts and oracles once each" do
      state =
        state()
        |> State.put(Model.AccountCreation, Model.account_creation(index: @account_pk))
        |> State.put(Model.AccountCreation, Model.account_creation(index: @created_pk))
        |> State.put(Model.Origin, Model.origin(index: {:contract_create_tx, @contract_pk}))
        |> State.put(Model.Origin, Model.origin(index: {:contract_call_tx, @contract_pk}))
        |> State.put(Model.Origin, Model.origin(index: {:spend_tx, @other_pk}))
        |> State.put(Model.ActiveOracle, Model.oracle(index: @oracle_pk))

      assert [@account_pk, @contract_pk, @oracle_pk, @created_pk] ==
               state |> AccountCounters.tracked_ids() |> Enum.sort()
    end
  end

  defp put_blocks(state, blocks) do
    Enum.reduce(blocks, state, fn {height, txi}, state ->
      State.put(
        state,
        Model.Block,
        Model.block(index: {height, -1}, tx_index: txi, hash: <<height::256>>)
      )
    end)
  end

  defp put_txs(state, txs) do
    Enum.reduce(txs, state, fn {txi, height}, state ->
      State.put(state, Model.Tx, Model.tx(index: txi, block_index: {height, 0}, id: <<txi::256>>))
    end)
  end

  defp put_fields(state, fields) do
    Enum.reduce(fields, state, fn {txi, pk}, state ->
      State.put(state, Model.Field, Model.field(index: {:spend_tx, 1, pk, txi}))
    end)
  end
end
