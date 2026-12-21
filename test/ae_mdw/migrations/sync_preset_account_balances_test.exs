defmodule AeMdw.Migrations.SyncPresetAccountBalancesTest do
  use ExUnit.Case, async: false

  import Mock

  alias AeMdw.Database
  alias AeMdw.Db.Model
  alias AeMdw.Db.State
  alias AeMdw.Migrations.SyncPresetAccountBalances

  require Model

  # priv/migrations isn't compiled in the test env
  unless Code.ensure_loaded?(SyncPresetAccountBalances) do
    Code.require_file("priv/migrations/20261120113000_sync_preset_account_balances.ex")
  end

  # above any height another test writes
  @height 9_200_000

  setup do
    [untracked_pk, stale_pk, current_pk, empty_pk, gone_pk] =
      for _i <- 1..5, do: :crypto.strong_rand_bytes(32)

    rows = [
      {Model.Block, Model.block(index: {@height, 0}, hash: <<@height::256>>)},
      # the last synced generation
      {Model.DeltaStat, Model.delta_stat(index: @height)},
      {Model.AccountBalance, Model.account_balance(index: stale_pk, balance: 3)},
      {Model.BalanceAccount, Model.balance_account(index: {3, stale_pk})},
      {Model.AccountBalance, Model.account_balance(index: current_pk, balance: 10)},
      {Model.BalanceAccount, Model.balance_account(index: {10, current_pk})}
    ]

    Enum.each(rows, fn {table, record} -> Database.dirty_write(table, record) end)

    on_exit(fn ->
      Database.dirty_delete(Model.Block, {@height, 0})
      Database.dirty_delete(Model.DeltaStat, @height)

      for pk <- [untracked_pk, stale_pk, current_pk, empty_pk, gone_pk] do
        Database.dirty_delete(Model.AccountBalance, pk)
        Database.dirty_delete(Model.BalanceAccount, {10, pk})
        Database.dirty_delete(Model.BalanceAccount, {3, pk})
      end
    end)

    %{
      untracked_pk: untracked_pk,
      stale_pk: stale_pk,
      current_pk: current_pk,
      empty_pk: empty_pk,
      gone_pk: gone_pk
    }
  end

  test "sets the balance of the preset accounts the node holds", ctx do
    assert {:ok, 2} = run_migration(ctx)

    state = State.new()

    for pubkey <- [ctx.untracked_pk, ctx.stale_pk, ctx.current_pk] do
      assert {:ok, Model.account_balance(balance: 10)} =
               State.get(state, Model.AccountBalance, pubkey)

      assert {:ok, _balance_account} = State.get(state, Model.BalanceAccount, {10, pubkey})
    end

    assert :not_found = State.get(state, Model.BalanceAccount, {3, ctx.stale_pk})
    # no balance and no row, as the node has none either
    assert :not_found = State.get(state, Model.AccountBalance, ctx.empty_pk)
    assert :not_found = State.get(state, Model.AccountBalance, ctx.gone_pk)

    assert {:ok, 0} = run_migration(ctx)
  end

  defp run_migration(ctx) do
    presets =
      Enum.map(
        [ctx.untracked_pk, ctx.stale_pk, ctx.current_pk, ctx.empty_pk, ctx.gone_pk],
        &{&1, 10}
      )

    accounts_tree =
      Enum.reduce(
        [{ctx.untracked_pk, 10}, {ctx.stale_pk, 10}, {ctx.current_pk, 10}, {ctx.empty_pk, 0}],
        :aec_trees.accounts(:aec_trees.new_without_backend()),
        fn {pubkey, balance}, tree ->
          pubkey |> :aec_accounts.new(balance) |> :aec_accounts_trees.enter(tree)
        end
      )

    trees = :aec_trees.set_accounts(:aec_trees.new_without_backend(), accounts_tree)

    with_mocks [
      {:aec_governance, [:passthrough], get_network_id: fn -> "ae_test" end},
      {:aec_fork_block_settings, [:passthrough], genesis_accounts: fn -> presets end},
      {:aec_db, [:passthrough],
       find_block_state_partial: fn <<@height::256>>, true, [:accounts] -> {:value, trees} end}
    ] do
      SyncPresetAccountBalances.run(State.new(), false)
    end
  end
end
