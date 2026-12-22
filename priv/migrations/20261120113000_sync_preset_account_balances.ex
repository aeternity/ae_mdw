defmodule AeMdw.Migrations.SyncPresetAccountBalances do
  @moduledoc """
  Sets the balance of the hardfork preset accounts to the node's.

  The Minerva, Fortuna and Lima presets were imported as internal transfers only, so
  the ones holding AE had no balance, or the preset amount after they had spent it.
  That left them out of the wealth ranking and the holders count.

  Runs before syncing starts. A rerun finds the same balances.
  """

  alias AeMdw.Db.Model
  alias AeMdw.Db.State
  alias AeMdw.Db.UpdateBalanceAccountMutation
  alias AeMdw.Node

  require Model

  @chunk_size 1_000

  @spec run(State.t(), boolean()) :: {:ok, non_neg_integer()}
  def run(state, _from_start?) do
    changes =
      state
      |> node_balances()
      |> Enum.filter(fn {pubkey, balance} -> balance_changed?(state, pubkey, balance) end)

    changes
    |> Stream.chunk_every(@chunk_size)
    |> Enum.each(fn chunk ->
      mutations =
        Enum.map(chunk, fn {pubkey, balance} ->
          UpdateBalanceAccountMutation.new(pubkey, balance)
        end)

      _state = State.commit_db(state, mutations)
    end)

    {:ok, length(changes)}
  end

  defp balance_changed?(state, pubkey, balance) do
    case State.get(state, Model.AccountBalance, pubkey) do
      {:ok, Model.account_balance(balance: stored)} -> stored != balance
      :not_found -> balance > 0
    end
  end

  defp preset_pubkeys do
    later_forks =
      if :aec_governance.get_network_id() in ["ae_uat", "ae_mainnet"] do
        [
          :aec_fork_block_settings.minerva_accounts(),
          :aec_fork_block_settings.fortuna_accounts(),
          Node.lima_accounts(),
          Node.lima_extra_accounts()
        ]
      else
        []
      end

    [:aec_fork_block_settings.genesis_accounts() | later_forks]
    |> Enum.flat_map(fn accounts -> Enum.map(accounts, fn {pubkey, _amount} -> pubkey end) end)
    |> Enum.uniq()
  end

  defp node_balances(state) do
    height = State.height(state)

    case State.prev(state, Model.Block, {height + 1, -1}) do
      {:ok, block_index} -> node_balances(state, height, block_index)
      :none -> []
    end
  end

  defp node_balances(state, height, block_index) do
    Model.block(hash: block_hash) = State.fetch!(state, Model.Block, block_index)

    case :aec_db.find_block_state_partial(block_hash, true, [:accounts]) do
      {:value, trees} ->
        accounts_tree = :aec_trees.accounts(trees)

        Enum.flat_map(preset_pubkeys(), fn pubkey ->
          case :aec_accounts_trees.lookup(pubkey, accounts_tree) do
            {:value, account} -> [{pubkey, :aec_accounts.balance(account)}]
            :none -> []
          end
        end)

      :none ->
        raise "the node has no state for the last block of generation #{height}, " <>
                "the last one mdw synced"
    end
  end
end
