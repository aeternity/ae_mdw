defmodule AeMdw.Aex9 do
  @moduledoc """
  Context module for dealing with Blocks.
  """

  alias :aeser_api_encoder, as: Enc
  alias AeMdw.AexnContracts
  alias AeMdw.Collection
  alias AeMdw.Db.Model
  alias AeMdw.Db.Origin
  alias AeMdw.Db.State
  alias AeMdw.Db.Util, as: DbUtil
  alias AeMdw.Error
  alias AeMdw.Error.Input, as: ErrInput
  alias AeMdw.Node.Db
  alias AeMdw.Sync.Hyperchain
  alias AeMdw.Util
  alias AeMdw.Validate

  import AeMdw.Util.Encoding

  require Model

  # This needs to be an actual type like AeMdw.Db.Aex9Token.t()
  @type aex9_token() :: map()
  @type aex9_balance() :: map()
  @type account_balance() :: map()
  @type aex9_balance_history_item() :: map()
  @type amount() :: non_neg_integer()

  @typep txi :: AeMdw.Txs.txi()

  @typep pagination :: Collection.direction_limit()
  @typep pubkey :: AeMdw.Node.Db.pubkey()
  @typep height_hash :: AeMdw.Node.Db.height_hash()
  @typep balances_cursor() :: binary()
  @typep account_balance_cursor() :: binary()
  @typep history_cursor() :: binary()
  @typep range() :: {:gen | :txi | :epoch, Range.t()} | nil
  @typep order_by() :: :pubkey | :amount
  @typep query() :: map()

  @type amounts :: map()

  @account_balances_concurrency 8

  @spec invalid_number_of_holders_reason() :: String.t()
  def invalid_number_of_holders_reason() do
    "Invalid number of holders"
  end

  @spec invalid_holder_balance_reason() :: String.t()
  def invalid_holder_balance_reason() do
    "Invalid holder balance"
  end

  @spec fetch_balances(State.t(), State.t(), pubkey(), boolean()) ::
          {:ok, amounts()} | {:error, Error.t()}
  def fetch_balances(state, async_state, contract_pk, top?) do
    if top? do
      case Db.aex9_balances(contract_pk, Db.top_height_hash(true)) do
        {:ok, amounts} ->
          {:ok, amounts}

        {:error, _reason} ->
          {:error, ErrInput.ContractDryRun.exception(value: encode_contract(contract_pk))}
      end
    else
      state = get_store_state(state, async_state, contract_pk)

      state
      |> Collection.stream(Model.Aex9EventBalance, {contract_pk, <<>>})
      |> Stream.take_while(&match?({^contract_pk, _address}, &1))
      |> Stream.map(&State.fetch!(state, Model.Aex9EventBalance, &1))
      |> Map.new(fn Model.aex9_event_balance(index: {_ct_pk, account_pk}, amount: amount) ->
        {{:address, account_pk}, amount}
      end)
      |> case do
        amounts when map_size(amounts) == 0 ->
          {:error,
           ErrInput.Aex9BalanceNotAvailable.exception(
             value: "contract #{encode_contract(contract_pk)}"
           )}

        %{{:address, <<>>} => nil} = amounts when map_size(amounts) == 1 ->
          {:ok, %{}}

        amounts ->
          {:ok, Map.delete(amounts, {:address, <<>>})}
      end
    end
  end

  @spec fetch_event_balances(
          State.t(),
          pubkey(),
          pagination(),
          balances_cursor() | nil,
          order_by(),
          query()
        ) ::
          {:ok, {balances_cursor() | nil, [{pubkey(), pubkey()}], balances_cursor() | nil}}
          | {:error, Error.t()}
  def fetch_event_balances(state, contract_id, pagination, cursor, :pubkey, query) do
    with {:ok, contract_pk} <- AexnContracts.validate_aex9(contract_id, state),
         {:ok, cursor} <- deserialize_event_balances_cursor(cursor),
         {:ok, filters} <- Util.convert_params(query, &convert_param/1),
         {:ok, creation_txi} <- get_aex9_contract(state, contract_pk),
         {:ok, streamer} <-
           event_balances_streamer(state, contract_pk, creation_txi, cursor, filters) do
      contract_id = encode_contract(contract_pk)

      paginated_balances =
        Collection.paginate(
          streamer,
          pagination,
          &render_aex9_balance(state, contract_id, &1),
          &serialize_event_balances_cursor/1
        )

      {:ok, paginated_balances}
    else
      {:error, reason} -> {:error, reason}
      :not_found -> {:error, ErrInput.NotFound.exception(value: contract_id)}
    end
  end

  def fetch_event_balances(state, contract_id, pagination, cursor, :amount, _query) do
    with {:ok, contract_pk} <- AexnContracts.validate_aex9(contract_id, state),
         {:ok, cursor_key} <- deserialize_balance_account_cursor(contract_pk, cursor) do
      key_boundary = {{contract_pk, 1, <<>>}, {contract_pk, Util.max_int(), <<>>}}
      contract_id = encode_contract(contract_pk)

      paginated_balances =
        (&Collection.stream(state, Model.Aex9BalanceAccount, &1, key_boundary, cursor_key))
        |> Collection.paginate(
          pagination,
          &render_aex9_balance(state, contract_id, &1),
          &serialize_balance_account_cursor/1
        )

      {:ok, paginated_balances}
    end
  end

  defp event_balances_streamer(state, contract_pk, creation_txi, cursor, %{block_hash: block_hash}) do
    with {:ok, {height, mbi}} <- ensure_contract_at_block(state, creation_txi, block_hash),
         block_type = if(mbi == -1, do: :key, else: :micro),
         {:ok, amounts} <- Db.aex9_balances(contract_pk, {block_type, height, block_hash}) do
      amounts =
        amounts
        |> Enum.reject(fn {{:address, _pk}, amount} -> amount == 0 end)
        |> Enum.map(fn {{:address, pk}, amount} -> {pk, amount} end)
        |> Enum.sort()

      {:ok,
       fn
         :forward when not is_nil(cursor) ->
           Enum.drop_while(amounts, fn {pk, _amount} -> pk < cursor end)

         :backward when not is_nil(cursor) ->
           amounts
           |> Enum.reverse()
           |> Enum.drop_while(fn {pk, _amount} -> pk > cursor end)

         :backward ->
           Enum.reverse(amounts)

         :forward ->
           amounts
       end}
    end
  end

  defp event_balances_streamer(state, contract_pk, _creation_txi, cursor, _query) do
    key_boundary = {{contract_pk, <<>>}, {contract_pk, Util.max_256bit_bin()}}
    cursor = if cursor, do: {contract_pk, cursor}, else: nil

    {:ok,
     fn direction ->
       state
       |> Collection.stream(Model.Aex9EventBalance, direction, key_boundary, cursor)
       |> Stream.reject(fn {_contract_pk, account_pk} -> account_pk == <<>> end)
       |> Stream.reject(fn key ->
         Model.aex9_event_balance(amount: amount) =
           State.fetch!(state, Model.Aex9EventBalance, key)

         amount == 0
       end)
     end}
  end

  @spec fetch_holders_count(State.t(), pubkey()) :: non_neg_integer()
  def fetch_holders_count(state, contract_pk) do
    key_boundary = {{contract_pk, <<>>}, {contract_pk, Util.max_256bit_bin()}}

    state
    |> Collection.stream(Model.Aex9EventBalance, :forward, key_boundary, nil)
    |> Stream.map(&State.fetch!(state, Model.Aex9EventBalance, &1))
    |> Enum.count(fn Model.aex9_event_balance(index: {_contract_pk, account_pk}, amount: amount) ->
      amount > 0 && account_pk != <<>>
    end)
  end

  @spec fetch_balance(pubkey(), pubkey(), height_hash() | nil) ::
          {:ok, aex9_balance()} | {:error, Error.t()}
  def fetch_balance(contract_pk, account_pk, height_hash) do
    case Db.aex9_balance(contract_pk, account_pk, height_hash) do
      {:ok, {amount, _height_hash}} ->
        {:ok, render_balance(contract_pk, {:address, account_pk}, amount)}

      {:error, _reason} ->
        {:error, ErrInput.ContractDryRun.exception(value: encode_contract(contract_pk))}
    end
  end

  @spec fetch_amount(State.t(), State.t(), pubkey(), pubkey()) ::
          {:ok, {number(), txi()}} | {:error, Error.t()}
  def fetch_amount(state, async_state, contract_pk, account_pk) do
    state = get_store_state(state, async_state, contract_pk, account_pk)

    case State.get(state, Model.Aex9EventBalance, {contract_pk, account_pk}) do
      {:ok, Model.aex9_event_balance(amount: amount, txi: call_txi)} ->
        {:ok, {amount, call_txi}}

      :not_found ->
        {:error,
         ErrInput.Aex9BalanceNotAvailable.exception(
           value: "{#{encode_contract(contract_pk)}, #{encode_account(account_pk)}}"
         )}
    end
  end

  @spec fetch_amount_and_keyblock(State.t(), State.t(), pubkey(), pubkey()) ::
          {:ok, {number(), Db.height_hash()}} | {:error, Error.t()}
  def fetch_amount_and_keyblock(state, async_state, contract_pk, account_pk) do
    with {:ok, {amount, call_txi}} <- fetch_amount(state, async_state, contract_pk, account_pk) do
      kbi = DbUtil.txi_to_gen(state, call_txi)
      Model.block(hash: kb_hash) = State.fetch!(state, Model.Block, {kbi, -1})

      {:ok, {amount, {:key, kbi, kb_hash}}}
    end
  end

  @spec fetch_account_balances(
          State.t(),
          pubkey(),
          account_balance_cursor(),
          pagination()
        ) ::
          {:ok,
           {account_balance_cursor() | nil, [account_balance()], account_balance_cursor() | nil}}
          | {:error, Error.t()}
  def fetch_account_balances(state, account_pk, cursor, pagination) do
    with {:ok, cursor} <- deserialize_account_balance_cursor(cursor) do
      type_height_hash = Db.top_height_hash(true)
      scope = {{account_pk, <<>>}, {account_pk, Util.max_256bit_bin()}}

      {prev_cursor, keys, next_cursor} =
        fn direction ->
          state
          |> Collection.stream(Model.Aex9AccountPresence, direction, scope, cursor)
          |> Stream.reject(fn {_account_pk, contract_pk} ->
            State.exists?(state, Model.AexnInvalidContract, {:aex9, contract_pk})
          end)
        end
        |> Collection.paginate(pagination, & &1, &serialize_account_balance_cursor/1)

      {:ok, {prev_cursor, render_account_balances(state, type_height_hash, keys), next_cursor}}
    end
  end

  @doc """
  The number of AEX9 tokens listed by `fetch_account_balances/4` for the account.
  """
  @spec count_account_balances(State.t(), pubkey()) :: non_neg_integer()
  def count_account_balances(state, account_pk) do
    scope = {{account_pk, <<>>}, {account_pk, Util.max_256bit_bin()}}

    state
    |> Collection.stream(Model.Aex9AccountPresence, :forward, scope, nil)
    |> Enum.count(fn {_account_pk, contract_pk} ->
      not State.exists?(state, Model.AexnInvalidContract, {:aex9, contract_pk})
    end)
  end

  # The dry-runs run concurrently. Their results are matched here, in the
  # caller, so a failed one raises here, not in a linked task.
  defp render_account_balances(state, type_height_hash, keys) do
    keys
    |> Task.async_stream(
      fn {account_pk, contract_pk} ->
        try do
          {:ok, Db.aex9_balance(contract_pk, account_pk, type_height_hash)}
        catch
          kind, reason -> {:caught, kind, reason, __STACKTRACE__}
        end
      end,
      ordered: true,
      timeout: :infinity,
      max_concurrency: min(@account_balances_concurrency, System.schedulers_online())
    )
    |> Enum.zip_with(keys, fn {:ok, result}, key ->
      render_account_balance(state, unwrap_caught(result), key)
    end)
  end

  defp unwrap_caught({:ok, result}), do: result

  defp unwrap_caught({:caught, kind, reason, stacktrace}),
    do: :erlang.raise(kind, reason, stacktrace)

  @spec fetch_balance_history(
          State.t(),
          pubkey(),
          pubkey(),
          range(),
          history_cursor(),
          pagination()
        ) ::
          {:ok, {history_cursor() | nil, [aex9_balance_history_item()], history_cursor() | nil}}
          | {:error, Error.t()}
  def fetch_balance_history(state, contract_pk, account_pk, range, cursor, pagination) do
    top_gen = last_indexed_gen(state)

    with {:ok, cursor} <- deserialize_history_cursor(cursor),
         {:ok, {first_gen, last_gen}} <- history_range(range, top_gen) do
      streamer =
        balance_history_streamer(%{
          account_pk: account_pk,
          contract_pk: contract_pk,
          range: {max(first_gen, first_balance_gen(state, contract_pk)), min(last_gen, top_gen)},
          cursor: cursor
        })

      paginated_history =
        Collection.paginate(
          streamer,
          pagination,
          &render_balance_history_item/1,
          &serialize_history_cursor/1
        )

      {:ok, paginated_history}
    end
  end

  defp balance_history_streamer(%{
         account_pk: account_pk,
         contract_pk: contract_pk,
         range: {first_gen, last_gen},
         cursor: cursor
       }) do
    fn direction ->
      direction
      |> history_gens(first_gen, last_gen, cursor)
      |> Stream.flat_map(fn gen ->
        type_height_hash = {:key, gen, DbUtil.height_hash(gen)}

        case Db.aex9_balance(contract_pk, account_pk, type_height_hash) do
          {:ok, {amount_or_nil, _height_hash}} ->
            [{contract_pk, account_pk, gen, amount_or_nil}]

          _invalid ->
            []
        end
      end)
    end
  end

  # A key block holds the state from before its own generation's micro blocks,
  # so the balance can be dry-run from the key block after the creation. On a
  # hyperchain the micro blocks come before their key block, so the creation
  # generation's own key block already holds the contract.
  defp first_balance_gen(state, contract_pk) do
    with {:ok, txi} when txi >= 0 <- Origin.tx_index(state, {:contract, contract_pk}),
         {:ok, Model.tx(block_index: {height, _mbi})} <- State.get(state, Model.Tx, txi) do
      if Hyperchain.hyperchain?(), do: height, else: height + 1
    else
      _no_creation -> 0
    end
  end

  defp history_range(nil, top_gen), do: {:ok, {0, top_gen}}
  defp history_range({:gen, first..last//_step}, _top_gen), do: {:ok, {first, last}}

  defp history_range(_scope, _top_gen),
    do: {:error, ErrInput.Scope.exception(value: "only gen scopes are supported")}

  # Gens past this one may have no key block to dry-run on yet.
  defp last_indexed_gen(state) do
    case DbUtil.last_gen(state) do
      {:ok, gen} -> gen
      :none -> -1
    end
  end

  # Like Collection.stream/5, a cursor outside the scope is moved to its edge.
  defp history_gens(:forward, first_gen, last_gen, cursor),
    do: max(first_gen, cursor || first_gen)..last_gen//1

  defp history_gens(:backward, first_gen, last_gen, cursor),
    do: min(last_gen, cursor || last_gen)..first_gen//-1

  defp serialize_account_balance_cursor(cursor),
    do: cursor |> :erlang.term_to_binary() |> Base.encode64(padding: false)

  defp deserialize_account_balance_cursor(nil), do: {:ok, nil}

  defp deserialize_account_balance_cursor(cursor_bin64) do
    with {:ok, cursor_bin} <- Base.decode64(cursor_bin64, padding: false),
         {<<_pk1::256>>, <<_pk2::256>>} = cursor <- :erlang.binary_to_term(cursor_bin, [:safe]) do
      {:ok, cursor}
    else
      _invalid -> {:error, ErrInput.Cursor.exception(value: cursor_bin64)}
    end
  rescue
    ArgumentError -> {:error, ErrInput.Cursor.exception(value: cursor_bin64)}
  end

  #
  # Private functions
  #
  defp get_store_state(state, async_state, contract_pk, account_pk \\ <<>>) do
    case State.next(async_state, Model.Aex9EventBalance, {contract_pk, account_pk}) do
      {:ok, {^contract_pk, _account_pk}} -> async_state
      _other -> state
    end
  end

  defp render_balance(contract_pk, {:address, account_pk}, amount) do
    %{
      contract: encode_contract(contract_pk),
      account: encode_account(account_pk),
      amount: amount
    }
  end

  defp render_balance_history_item({contract_pk, account_pk, gen, amount_or_nil}) do
    contract_pk
    |> render_balance({:address, account_pk}, amount_or_nil)
    |> Map.put(:height, gen)
  end

  defp render_account_balance(state, balance_result, {account_pk, contract_pk}) do
    {:ok, {amount, _height_hash}} = balance_result

    Model.aexn_contract(txi_idx: {create_txi, _idx}, meta_info: {name, symbol, dec}) =
      State.fetch!(state, Model.AexnContract, {:aex9, contract_pk})

    Model.aex9_account_presence(txi: call_txi) =
      State.fetch!(state, Model.Aex9AccountPresence, {account_pk, contract_pk})

    Model.tx(id: tx_hash, block_index: {height, _mbi} = block_index) =
      State.fetch!(state, Model.Tx, call_txi)

    Model.block(hash: block_hash) = State.fetch!(state, Model.Block, block_index)

    tx_type = if create_txi == call_txi, do: :contract_create_tx, else: :contract_call_tx

    %{
      contract_id: encode_contract(contract_pk),
      block_hash: encode(:micro_block_hash, block_hash),
      tx_hash: encode(:tx_hash, tx_hash),
      tx_index: call_txi,
      tx_type: tx_type,
      height: height,
      amount: amount,
      decimals: dec,
      token_symbol: symbol,
      token_name: name
    }
  end

  defp deserialize_history_cursor(nil), do: {:ok, nil}

  defp deserialize_history_cursor(cursor) do
    case Util.parse_int(cursor) do
      {:ok, height} -> {:ok, height}
      :error -> {:error, ErrInput.Cursor.exception(value: cursor)}
    end
  end

  defp serialize_history_cursor({_contract_pk, _account_pk, gen, _amount_or_nil}) do
    gen
  end

  defp serialize_event_balances_cursor({_contract_pk, account_pk}), do: encode_account(account_pk)

  defp deserialize_event_balances_cursor(nil), do: {:ok, nil}

  defp deserialize_event_balances_cursor(account_id) do
    case Validate.id(account_id, [:account_pubkey]) do
      {:ok, account_pk} -> {:ok, account_pk}
      {:error, _reason} -> {:error, ErrInput.Cursor.exception(value: account_id)}
    end
  end

  defp serialize_balance_account_cursor({_contract_pk, amount, account_pk}),
    do: "#{amount}|#{encode_account(account_pk)}"

  defp deserialize_balance_account_cursor(_contract_pk, nil), do: {:ok, nil}

  defp deserialize_balance_account_cursor(contract_pk, cursor) do
    with [amount, account_pk] <- String.split(cursor, "|"),
         {amount_int, ""} <- Integer.parse(amount),
         {:ok, account_pk} <- Validate.id(account_pk, [:account_pubkey]) do
      {:ok, {contract_pk, amount_int, account_pk}}
    else
      _error ->
        {:error, ErrInput.Cursor.exception(value: cursor)}
    end
  end

  defp convert_param({"block_hash", block_hash}) when is_binary(block_hash) do
    case Validate.hash(block_hash, :key_block_hash) do
      {:ok, hash} ->
        {:ok, {:block_hash, hash}}

      {:error, _error} ->
        with {:ok, hash} <- Validate.hash(block_hash, :micro_block_hash) do
          {:ok, {:block_hash, hash}}
        end
    end
  end

  defp convert_param(other_param), do: {:error, ErrInput.Query.exception(value: other_param)}

  defp get_aex9_contract(state, contract_pk) do
    case State.get(state, Model.AexnContract, {:aex9, contract_pk}) do
      {:ok, Model.aexn_contract(txi_idx: {txi, _idx})} -> {:ok, txi}
      :not_found -> :not_found
    end
  end

  defp ensure_contract_at_block(state, creation_txi, block_hash) do
    with block_index when block_index != nil <- DbUtil.block_hash_to_bi(state, block_hash),
         Model.tx(block_index: contract_block_index) when contract_block_index <= block_index <-
           State.fetch!(state, Model.Tx, creation_txi) do
      {:ok, block_index}
    else
      _error_or_not_found -> :not_found
    end
  end

  defp render_aex9_balance(state, contract_id, {contract_pk, account_pk})
       when is_binary(account_pk) do
    Model.aex9_event_balance(amount: amount) =
      State.fetch!(state, Model.Aex9EventBalance, {contract_pk, account_pk})

    render_aex9_balance(state, contract_id, {contract_pk, amount, account_pk})
  end

  defp render_aex9_balance(state, contract_id, {contract_pk, amount, account_pk}) do
    Model.aex9_balance_account(txi: txi, log_idx: log_idx) =
      State.fetch!(state, Model.Aex9BalanceAccount, {contract_pk, amount, account_pk})

    Model.tx(id: tx_hash, block_index: block_index) = State.fetch!(state, Model.Tx, txi)

    Model.block(index: {height, _mbi}, hash: block_hash) =
      State.fetch!(state, Model.Block, block_index)

    %{
      contract_id: contract_id,
      account_id: Enc.encode(:account_pubkey, account_pk),
      block_hash: Enc.encode(:micro_block_hash, block_hash),
      height: height,
      last_tx_hash: Enc.encode(:tx_hash, tx_hash),
      last_log_idx: log_idx,
      amount: amount
    }
  end

  defp render_aex9_balance(state, contract_id, {account_pk, amount}) do
    state
    |> render_aex9_balance(contract_id, {Validate.id!(contract_id), account_pk})
    |> Map.put(:amount, amount)
  end
end
