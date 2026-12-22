defmodule AeMdwWeb.ActivitiesControllerTest do
  use AeMdwWeb.ConnCase, async: false
  @moduletag skip_store: true

  alias :aeser_api_encoder, as: Enc
  alias AeMdw.Contract
  alias AeMdw.Db.Contract, as: DbContract
  alias AeMdw.Db.Format
  alias AeMdw.Db.Model
  alias AeMdw.Db.Store
  alias AeMdw.Db.Origin
  alias AeMdw.Db.Sync.Transaction
  alias AeMdw.Fields
  alias AeMdw.Node
  alias AeMdw.Node.Db
  alias AeMdw.TestSamples, as: TS
  alias AeMdw.Txs
  alias AeMdw.Db.Util, as: DbUtil

  import Mock

  require Model

  setup_all _context do
    :persistent_term.put({Origin, :hardforks_contracts}, [])
    :ok
  end

  describe "account_activities" do
    test "it returns all transaction events that have the account on any field", %{conn: conn} do
      account_pk = TS.address(0)
      next_account_pk = TS.address(1)
      account = Enc.encode(:account_pubkey, account_pk)
      account_id = :aeser_id.create(:account, account_pk)
      height = 398
      mbi = 2
      kb_hash = TS.key_block_hash(0)
      mb_hash = TS.micro_block_hash(0)
      enc_mb_hash = Enc.encode(:micro_block_hash, mb_hash)
      decoded_tx_hash1 = TS.tx_hash(0)
      decoded_tx_hash2 = TS.tx_hash(1)
      decoded_tx_hash3 = TS.tx_hash(2)

      {:ok, aetx} =
        :aec_spend_tx.new(%{
          sender_id: account_id,
          recipient_id: account_id,
          amount: 2,
          fee: 3,
          nonce: 4,
          payload: ""
        })

      {:spend_tx, tx} = :aetx.specialize_type(aetx)
      signed_tx = :aetx_sign.new(aetx, [])

      store =
        empty_store()
        |> Store.put(Model.Field, Model.field(index: {:contract_call_tx, 1, account_pk, 1}))
        |> Store.put(
          Model.Tx,
          Model.tx(index: 1, block_index: {height, mbi}, id: decoded_tx_hash1)
        )
        |> Store.put(Model.Field, Model.field(index: {:contract_call_tx, 1, account_pk, 2}))
        |> Store.put(
          Model.Tx,
          Model.tx(index: 2, block_index: {height, mbi}, id: decoded_tx_hash2)
        )
        |> Store.put(Model.Field, Model.field(index: {:contract_call_tx, 1, account_pk, 3}))
        |> Store.put(
          Model.Tx,
          Model.tx(index: 3, block_index: {height, mbi}, id: decoded_tx_hash3)
        )
        |> Store.put(
          Model.Field,
          Model.field(index: {:contract_create_tx, nil, next_account_pk, 4})
        )
        |> Store.put(Model.Block, Model.block(index: {height, -1}, hash: kb_hash))
        |> Store.put(Model.Block, Model.block(index: {height, mbi}, hash: mb_hash))

      with_mocks [
        {Db, [],
         [
           get_tx_data: fn _tx_hash ->
             {"", :spend_tx, signed_tx, tx}
           end,
           get_block_time: fn _block_hash ->
             456
           end
         ]},
        {:aec_db, [], [get_header: fn _block_hash -> :header end]},
        {:aetx_sign, [:passthrough],
         [serialize_for_client: fn :header, ^signed_tx -> %{"tx" => %{}} end]}
      ] do
        assert %{"prev" => nil, "data" => [tx3, tx2, tx1], "next" => _next_url} =
                 conn
                 |> with_store(store)
                 |> get("/v3/accounts/#{account}/activities")
                 |> json_response(200)

        assert %{
                 "height" => ^height,
                 "block_hash" => ^enc_mb_hash,
                 "block_time" => 456,
                 "type" => "ContractCallTxEvent",
                 "payload" => %{"micro_index" => ^mbi}
               } = tx1

        assert %{
                 "height" => ^height,
                 "block_hash" => ^enc_mb_hash,
                 "block_time" => 456,
                 "type" => "ContractCallTxEvent",
                 "payload" => %{"micro_index" => ^mbi}
               } = tx2

        assert %{
                 "height" => ^height,
                 "block_hash" => ^enc_mb_hash,
                 "type" => "ContractCallTxEvent",
                 "payload" => %{"micro_index" => ^mbi}
               } = tx3
      end
    end

    test "it returns all transaction events that have the account on any field forward with limit = 2",
         %{conn: conn} do
      account_pk = TS.address(0)
      account = Enc.encode(:account_pubkey, account_pk)
      account_id = :aeser_id.create(:account, account_pk)
      height = 398
      mbi = 2
      kb_hash = TS.key_block_hash(0)
      mb_hash = TS.micro_block_hash(0)
      enc_mb_hash = Enc.encode(:micro_block_hash, mb_hash)

      {:ok, aetx} =
        :aec_spend_tx.new(%{
          sender_id: account_id,
          recipient_id: account_id,
          amount: 2,
          fee: 3,
          nonce: 4,
          payload: ""
        })

      {:spend_tx, tx} = :aetx.specialize_type(aetx)
      signed_tx = :aetx_sign.new(aetx, [])

      store =
        empty_store()
        |> Store.put(Model.Field, Model.field(index: {:contract_call_tx, 1, account_pk, 1}))
        |> Store.put(Model.Tx, Model.tx(index: 1, block_index: {height, mbi}, id: "hash1"))
        |> Store.put(Model.Field, Model.field(index: {:contract_call_tx, 1, account_pk, 2}))
        |> Store.put(Model.Tx, Model.tx(index: 2, block_index: {height, mbi}, id: "hash2"))
        |> Store.put(Model.Field, Model.field(index: {:contract_call_tx, 1, account_pk, 3}))
        |> Store.put(Model.Tx, Model.tx(index: 3, block_index: {height, mbi}, id: "hash3"))
        |> Store.put(Model.Block, Model.block(index: {height, -1}, hash: kb_hash))
        |> Store.put(Model.Block, Model.block(index: {height, mbi}, hash: mb_hash))

      with_mocks [
        {Db, [],
         [
           get_tx_data: fn
             "hash1" ->
               {"", :spend_tx, signed_tx, tx}

             "hash2" ->
               {"", :spend_tx, signed_tx, tx}
           end,
           get_block_time: fn _block_hash ->
             456
           end
         ]},
        {:aec_db, [], [get_header: fn _block_hash -> :header end]},
        {:aetx_sign, [:passthrough],
         [serialize_for_client: fn :header, ^signed_tx -> %{"tx" => %{}} end]}
      ] do
        assert %{"prev" => nil, "data" => [tx1, tx2], "next" => next_url} =
                 conn
                 |> with_store(store)
                 |> get("/v3/accounts/#{account}/activities", direction: "forward", limit: 2)
                 |> json_response(200)

        assert %{
                 "height" => ^height,
                 "block_hash" => ^enc_mb_hash,
                 "block_time" => 456,
                 "type" => "ContractCallTxEvent",
                 "payload" => %{"micro_index" => ^mbi}
               } = tx1

        assert %{
                 "height" => ^height,
                 "block_hash" => ^enc_mb_hash,
                 "block_time" => 456,
                 "type" => "ContractCallTxEvent",
                 "payload" => %{"micro_index" => ^mbi}
               } = tx2

        assert %URI{query: query} = URI.parse(next_url)

        assert %{"cursor" => _cursor, "direction" => "forward", "limit" => "2"} =
                 URI.decode_query(query)
      end
    end

    test "when the account belongs to more than one field, it dedeups them", %{conn: conn} do
      account_pk = TS.address(0)
      next_account_pk = TS.address(1)
      account = Enc.encode(:account_pubkey, account_pk)
      account_id = :aeser_id.create(:account, account_pk)
      height = 398
      mbi = 2
      kb_hash = TS.key_block_hash(0)
      mb_hash = TS.micro_block_hash(0)
      enc_mb_hash = Enc.encode(:micro_block_hash, mb_hash)
      decoded_tx_hash1 = TS.tx_hash(0)
      decoded_tx_hash2 = TS.tx_hash(1)

      {:ok, aetx} =
        :aec_spend_tx.new(%{
          sender_id: account_id,
          recipient_id: account_id,
          amount: 2,
          fee: 3,
          nonce: 4,
          payload: ""
        })

      {:spend_tx, tx} = :aetx.specialize_type(aetx)
      signed_tx = :aetx_sign.new(aetx, [])

      store =
        empty_store()
        |> Store.put(Model.Field, Model.field(index: {:contract_call_tx, 1, account_pk, 1}))
        |> Store.put(
          Model.Tx,
          Model.tx(index: 1, block_index: {height, mbi}, id: decoded_tx_hash1)
        )
        |> Store.put(Model.Field, Model.field(index: {:contract_call_tx, 2, account_pk, 1}))
        |> Store.put(Model.Field, Model.field(index: {:contract_call_tx, 1, account_pk, 2}))
        |> Store.put(
          Model.Tx,
          Model.tx(index: 2, block_index: {height, mbi}, id: decoded_tx_hash2)
        )
        |> Store.put(
          Model.Field,
          Model.field(index: {:contract_create_tx, nil, next_account_pk, 4})
        )
        |> Store.put(Model.Block, Model.block(index: {height, -1}, hash: kb_hash))
        |> Store.put(Model.Block, Model.block(index: {height, mbi}, hash: mb_hash))

      with_mocks [
        {Db, [],
         [
           get_tx_data: fn _tx_hash ->
             {"", :spend_tx, signed_tx, tx}
           end,
           get_block_time: fn _block_hash ->
             456
           end
         ]},
        {:aec_db, [], [get_header: fn _block_hash -> :header end]},
        {:aetx_sign, [:passthrough],
         [serialize_for_client: fn :header, ^signed_tx -> %{"tx" => %{}} end]}
      ] do
        assert %{"prev" => nil, "data" => [tx2, tx1], "next" => _next_url} =
                 conn
                 |> with_store(store)
                 |> get("/v3/accounts/#{account}/activities")
                 |> json_response(200)

        assert %{
                 "height" => ^height,
                 "block_hash" => ^enc_mb_hash,
                 "block_time" => 456,
                 "type" => "ContractCallTxEvent",
                 "payload" => %{"micro_index" => ^mbi}
               } = tx1

        assert %{
                 "height" => ^height,
                 "block_hash" => ^enc_mb_hash,
                 "block_time" => 456,
                 "type" => "ContractCallTxEvent",
                 "payload" => %{"micro_index" => ^mbi}
               } = tx2
      end
    end

    test "when it has int contract calls internally", %{conn: conn} do
      contract_pk = TS.address(0)
      contract = Enc.encode(:contract_pubkey, contract_pk)
      account_pk = TS.address(1)
      account_id = :aeser_id.create(:account, account_pk)
      height = 398
      mbi = 2
      create_txi = 432
      kb_hash = TS.key_block_hash(0)
      mb_hash = TS.micro_block_hash(0)
      enc_mb_hash = Enc.encode(:micro_block_hash, mb_hash)

      {:ok, aetx} =
        :aec_spend_tx.new(%{
          sender_id: account_id,
          recipient_id: account_id,
          amount: 2,
          fee: 3,
          nonce: 4,
          payload: ""
        })

      {:spend_tx, tx} = :aetx.specialize_type(aetx)

      store =
        empty_store()
        |> Store.put(
          Model.Field,
          Model.field(index: {:contract_create_tx, nil, contract_pk, create_txi})
        )
        |> Store.put(
          Model.GrpIntContractCall,
          Model.grp_int_contract_call(index: {create_txi, 1, 0})
        )
        |> Store.put(Model.IntContractCall, Model.int_contract_call(index: {1, 0}))
        |> Store.put(
          Model.GrpIntContractCall,
          Model.grp_int_contract_call(index: {create_txi, 1, 1})
        )
        |> Store.put(Model.IntContractCall, Model.int_contract_call(index: {1, 1}))
        |> Store.put(Model.Tx, Model.tx(index: 1, block_index: {height, mbi}, id: "hash1"))
        |> Store.put(
          Model.GrpIntContractCall,
          Model.grp_int_contract_call(index: {create_txi, 2, 0})
        )
        |> Store.put(Model.IntContractCall, Model.int_contract_call(index: {2, 0}))
        |> Store.put(
          Model.GrpIntContractCall,
          Model.grp_int_contract_call(index: {create_txi, 2, 1})
        )
        |> Store.put(Model.IntContractCall, Model.int_contract_call(index: {2, 1}))
        |> Store.put(Model.Tx, Model.tx(index: 2, block_index: {height, mbi}, id: "hash2"))
        |> Store.put(Model.Block, Model.block(index: {height, -1}, hash: kb_hash))
        |> Store.put(Model.Block, Model.block(index: {height, mbi}, hash: mb_hash))

      with_mocks [
        {Db, [],
         [
           get_tx_data: fn
             "hash1" ->
               {"", :spend_tx, aetx, tx}

             "hash2" ->
               {"", :spend_tx, aetx, tx}
           end,
           get_block_time: fn _block_hash ->
             456
           end
         ]},
        {:aec_db, [], [get_header: fn _block_hash -> :header end]},
        {:aetx_sign, [], [serialize_for_client: fn :header, ^aetx -> %{} end]},
        {Format, [], [to_map: fn _state, _record, _tab -> %{} end]}
      ] do
        assert %{"prev" => nil, "data" => [tx1, tx2], "next" => next_url} =
                 conn
                 |> with_store(store)
                 |> get("/v3/accounts/#{contract}/activities", direction: "forward", limit: 2)
                 |> json_response(200)

        assert %{
                 "height" => ^height,
                 "block_hash" => ^enc_mb_hash,
                 "block_time" => 456,
                 "type" => "InternalContractCallEvent"
               } = tx1

        assert %{
                 "height" => ^height,
                 "block_hash" => ^enc_mb_hash,
                 "block_time" => 456,
                 "type" => "InternalContractCallEvent"
               } = tx2

        assert %URI{query: query} = URI.parse(next_url)

        assert %{"cursor" => _cursor, "direction" => "forward", "limit" => "2"} =
                 URI.decode_query(query)
      end
    end

    test "when it has int contract calls externally", %{conn: conn} do
      contract_pk = TS.address(0)
      contract = Enc.encode(:contract_pubkey, contract_pk)
      account_pk = TS.address(1)
      account_id = :aeser_id.create(:account, account_pk)
      height = 398
      mbi = 2
      kb_hash = TS.key_block_hash(0)
      mb_hash = TS.micro_block_hash(0)
      enc_mb_hash = Enc.encode(:micro_block_hash, mb_hash)

      {:ok, aetx1} =
        :aec_spend_tx.new(%{
          sender_id: account_id,
          recipient_id: account_id,
          amount: 111,
          fee: 3,
          nonce: 4,
          payload: ""
        })

      {:spend_tx, tx1} = :aetx.specialize_type(aetx1)

      {:ok, aetx2} =
        :aec_spend_tx.new(%{
          sender_id: account_id,
          recipient_id: account_id,
          amount: 222,
          fee: 3,
          nonce: 4,
          payload: ""
        })

      {:spend_tx, tx2} = :aetx.specialize_type(aetx2)

      {:ok, aetx3} =
        :aec_spend_tx.new(%{
          sender_id: account_id,
          recipient_id: account_id,
          amount: 333,
          fee: 3,
          nonce: 4,
          payload: ""
        })

      store =
        empty_store()
        |> Store.put(
          Model.IdIntContractCall,
          Model.id_int_contract_call(index: {contract_pk, 1, 1, 0})
        )
        |> Store.put(Model.IntContractCall, Model.int_contract_call(index: {1, 0}, tx: aetx1))
        |> Store.put(
          Model.IdIntContractCall,
          Model.id_int_contract_call(index: {contract_pk, 1, 1, 1})
        )
        |> Store.put(Model.IntContractCall, Model.int_contract_call(index: {1, 1}, tx: aetx2))
        |> Store.put(Model.Tx, Model.tx(index: 1, block_index: {height, mbi}, id: "hash1"))
        |> Store.put(
          Model.IdIntContractCall,
          Model.id_int_contract_call(index: {contract_pk, 3, 2, 0})
        )
        |> Store.put(Model.IntContractCall, Model.int_contract_call(index: {2, 0}, tx: aetx3))
        |> Store.put(
          Model.IdIntContractCall,
          Model.id_int_contract_call(index: {contract_pk, 1, 2, 1})
        )
        |> Store.put(Model.IntContractCall, Model.int_contract_call(index: {2, 1}, tx: aetx3))
        |> Store.put(Model.Tx, Model.tx(index: 2, block_index: {height, mbi}, id: "hash2"))
        |> Store.put(Model.Block, Model.block(index: {height, -1}, hash: kb_hash))
        |> Store.put(Model.Block, Model.block(index: {height, mbi}, hash: mb_hash))

      with_mocks [
        {Db, [],
         [
           get_tx_data: fn
             "hash1" ->
               {"", :spend_tx, aetx1, tx1}

             "hash2" ->
               {"", :spend_tx, aetx2, tx2}
           end,
           get_block_time: fn _block_hash ->
             456
           end
         ]},
        {:aec_db, [], [get_header: fn _block_hash -> :header end]},
        {:aetx_sign, [:passthrough], [serialize_for_client: fn :header, _aetx -> %{} end]}
      ] do
        assert %{"prev" => nil, "data" => [tx1] = data1, "next" => next_url} =
                 conn
                 |> with_store(store)
                 |> get("/v3/accounts/#{contract}/activities", direction: "forward", limit: 1)
                 |> json_response(200)

        assert %{
                 "height" => ^height,
                 "block_hash" => ^enc_mb_hash,
                 "block_time" => 456,
                 "type" => "InternalContractCallEvent",
                 "payload" => %{"internal_tx" => %{"amount" => 111}, "local_idx" => 0}
               } = tx1

        assert %{"prev" => prev_url, "data" => [tx2], "next" => _next_url} =
                 conn
                 |> with_store(store)
                 |> get(next_url)
                 |> json_response(200)

        assert %{
                 "height" => ^height,
                 "block_hash" => ^enc_mb_hash,
                 "block_time" => 456,
                 "type" => "InternalContractCallEvent",
                 "payload" => %{"internal_tx" => %{"amount" => 222}, "local_idx" => 1}
               } = tx2

        assert %{"data" => ^data1} =
                 conn
                 |> with_store(store)
                 |> get(prev_url)
                 |> json_response(200)
      end
    end

    test "when it has dex swap events", %{conn: conn} do
      contract_pk1 = :crypto.strong_rand_bytes(32)
      contract_pk2 = :crypto.strong_rand_bytes(32)
      contract_id1 = :aeser_id.create(:contract, contract_pk1)
      contract_id2 = :aeser_id.create(:contract, contract_pk2)

      account_pk = TS.address(0)
      account = Enc.encode(:account_pubkey, account_pk)
      account_id = :aeser_id.create(:account, account_pk)
      create_txi1 = 1
      create_txi2 = 2
      txi1 = 3
      txi2 = 4

      height = 500
      mbi = 2
      kb_hash = TS.key_block_hash(0)
      mb_hash = TS.micro_block_hash(0)

      {:ok, contract_call1_aetx} =
        :aect_call_tx.new(%{
          caller_id: account_id,
          nonce: 2,
          contract_id: contract_id1,
          abi_version: 2,
          fee: 1,
          amount: 1,
          gas: 1,
          gas_price: 1,
          call_data: ""
        })

      {:contract_call_tx, contract_call1_tx} = :aetx.specialize_type(contract_call1_aetx)
      contract_call1_signed_tx = :aetx_sign.new(contract_call1_aetx, [])

      {:ok, contract_call2_aetx} =
        :aect_call_tx.new(%{
          caller_id: account_id,
          nonce: 2,
          contract_id: contract_id2,
          abi_version: 2,
          fee: 1,
          amount: 1,
          gas: 1,
          gas_price: 1,
          call_data: ""
        })

      {:contract_call_tx, contract_call2_tx} = :aetx.specialize_type(contract_call2_aetx)
      contract_call2_signed_tx = :aetx_sign.new(contract_call2_aetx, [])

      token_name1 = "TOKEN1"
      token_name2 = "TOKEN2"
      contract_amount1 = 100

      store =
        empty_store()
        |> Store.put(
          Model.DexAccountSwapTokens,
          Model.dex_account_swap_tokens(index: {account_pk, create_txi1, txi1, 1111})
        )
        |> Store.put(
          Model.ContractLog,
          Model.contract_log(index: {create_txi1, txi1, 1111})
        )
        |> Store.put(
          Model.DexAccountSwapTokens,
          Model.dex_account_swap_tokens(index: {account_pk, create_txi2, txi2, 4111})
        )
        |> Store.put(
          Model.ContractLog,
          Model.contract_log(index: {create_txi2, txi2, 4111})
        )
        |> Store.put(Model.Tx, Model.tx(index: 1, block_index: {height, mbi}, id: "tx-hash1"))
        |> Store.put(Model.Tx, Model.tx(index: 2, block_index: {height, mbi}, id: "tx-hash2"))
        |> Store.put(Model.Block, Model.block(index: {height, -1}, hash: kb_hash))
        |> Store.put(Model.Block, Model.block(index: {height, mbi}, hash: mb_hash))
        |> Store.put(
          Model.Aex9ContractBalance,
          Model.aex9_contract_balance(
            index: contract_pk1,
            amount: contract_amount1
          )
        )
        |> Store.put(
          Model.RevOrigin,
          Model.rev_origin(index: {{create_txi1, -1}, :contract_call_tx}, pubkey: contract_pk1)
        )
        |> Store.put(
          Model.RevOrigin,
          Model.rev_origin(index: {{create_txi2, -1}, :contract_call_tx}, pubkey: contract_pk2)
        )
        |> Store.put(
          Model.AexnContract,
          Model.aexn_contract(
            index: {:aex9, contract_pk1},
            meta_info: {token_name1, "TK1", 18}
          )
        )
        |> Store.put(
          Model.AexnContract,
          Model.aexn_contract(
            index: {:aex9, contract_pk2},
            meta_info: {token_name2, "TK2", 18}
          )
        )

      with_mocks [
        {Db, [:passthrough],
         [
           get_tx_data: fn
             "tx-hash1" -> {"", :contract_call_tx, contract_call1_signed_tx, contract_call1_tx}
             "tx-hash2" -> {"", :contract_call_tx, contract_call2_signed_tx, contract_call2_tx}
           end,
           get_block_time: fn _block_hash ->
             456
           end
         ]},
        {DbContract, [],
         [
           call_info: fn _state, _contract_pk, _txi -> :not_found end,
           call_fun_arg_res: fn _state, _contract_pk, _txi ->
             %{
               function: "fun",
               arguments: [],
               result: :ok,
               return: :ok
             }
           end,
           get_aexn_type: fn _state, _contract_pk -> :aex9 end
         ]},
        {Contract, [:passthrough],
         call_rec: fn _signed_tx, _contract_pk, _block_hash -> {:error, :nocallrec} end},
        {:aec_db, [], [get_header: fn _block_hash -> :header end]},
        {:aetx_sign, [:passthrough],
         [
           serialize_for_client: fn :header, signed_tx ->
             aetx = :aetx_sign.tx(signed_tx)
             {mod, tx_rec} = :aetx.specialize_callback(aetx)
             %{"tx" => mod.for_client(tx_rec)}
           end
         ]}
      ] do
        assert %{"prev" => nil, "data" => [tx1, tx2], "next" => _next_url} =
                 conn
                 |> with_store(store)
                 |> get("/v3/accounts/#{account}/activities", owned_only: 1, direction: "forward")
                 |> json_response(200)

        assert %{
                 "height" => ^height,
                 "type" => "DexSwapEvent",
                 "payload" => %{
                   "token_name" => ^token_name1,
                   "tx" => _tx,
                   "amount" => ^contract_amount1
                 }
               } = tx1

        assert %{
                 "height" => ^height,
                 "type" => "DexSwapEvent",
                 "payload" => %{
                   "token_name" => ^token_name2,
                   "tx" => _tx,
                   "amount" => 0
                 }
               } = tx2
      end
    end

    test "when it has int transfers from oracle rewards or name fees", %{conn: conn} do
      account_pk = TS.address(0)
      account = Enc.encode(:account_pubkey, account_pk)
      height = 398
      height2 = height + 1
      [txi1, txi2, txi3, txi4] = [123, 456, 789, 987]
      kb_hash = TS.key_block_hash(0)
      kb_hash2 = TS.key_block_hash(1)
      mb_hash1 = TS.micro_block_hash(0)
      enc_kb_hash2 = Enc.encode(:key_block_hash, kb_hash2)
      enc_mb_hash1 = Enc.encode(:micro_block_hash, mb_hash1)
      mb_hash2 = TS.micro_block_hash(1)
      enc_mb_hash2 = Enc.encode(:micro_block_hash, mb_hash2)

      store =
        empty_store()
        |> Store.put(
          Model.TargetKindIntTransferTx,
          Model.target_kind_int_transfer_tx(
            index: {account_pk, "reward_oracle", {height, {txi1, -1}}, {txi1, -1}}
          )
        )
        |> Store.put(
          Model.IntTransferTx,
          Model.int_transfer_tx(
            index: {{height, {txi1, -1}}, "reward_oracle", account_pk, {txi1, -1}},
            amount: 10
          )
        )
        |> Store.put(Model.Tx, Model.tx(index: txi1, block_index: {height, 0}, id: "hash1"))
        |> Store.put(
          Model.TargetKindIntTransferTx,
          Model.target_kind_int_transfer_tx(
            index: {account_pk, "fee_lock_name", {height, {txi2, -1}}, {txi2, -1}}
          )
        )
        |> Store.put(
          Model.IntTransferTx,
          Model.int_transfer_tx(
            index: {{height, {txi2, -1}}, "fee_lock_name", account_pk, {txi2, -1}},
            amount: 20
          )
        )
        |> Store.put(Model.Tx, Model.tx(index: txi2, block_index: {height, 1}, id: "hash2"))
        |> Store.put(
          Model.TargetKindIntTransferTx,
          Model.target_kind_int_transfer_tx(
            index: {account_pk, "fee_lock_name", {height, {txi3, -1}}, {txi3, -1}}
          )
        )
        |> Store.put(
          Model.IntTransferTx,
          Model.int_transfer_tx(
            index: {{height, {txi3, -1}}, "fee_lock_name", account_pk, {txi3, -1}},
            amount: 30
          )
        )
        |> Store.put(
          Model.TargetKindIntTransferTx,
          Model.target_kind_int_transfer_tx(
            index: {account_pk, "fee_lock_name", {height2, -1}, {txi4, -1}}
          )
        )
        |> Store.put(
          Model.IntTransferTx,
          Model.int_transfer_tx(
            index: {{height2, -1}, "fee_lock_name", account_pk, {txi4, -1}},
            amount: 40
          )
        )
        |> Store.put(Model.Tx, Model.tx(index: txi3, block_index: {height, 1}, id: "hash3"))
        |> Store.put(Model.Tx, Model.tx(index: txi4, block_index: {height2, 1}, id: "hash4"))
        |> Store.put(Model.Block, Model.block(index: {height, -1}, hash: kb_hash, tx_index: txi1))
        |> Store.put(Model.Block, Model.block(index: {height, 0}, hash: mb_hash1, tx_index: txi2))
        |> Store.put(Model.Block, Model.block(index: {height, 1}, hash: mb_hash2, tx_index: txi3))
        |> Store.put(
          Model.Block,
          Model.block(index: {height2, -1}, hash: kb_hash2, tx_index: txi4)
        )

      with_mocks [
        {Db, [:passthrough],
         [
           get_block_time: fn _block_hash ->
             456
           end
         ]}
      ] do
        assert %{"prev" => nil, "data" => [activity1, activity2] = data, "next" => next_url} =
                 conn
                 |> with_store(store)
                 |> get("/v3/accounts/#{account}/activities", direction: "forward", limit: 2)
                 |> json_response(200)

        assert %{
                 "height" => ^height,
                 "block_hash" => ^enc_mb_hash1,
                 "type" => "InternalTransferEvent",
                 "payload" => %{
                   "kind" => "reward_oracle",
                   "amount" => 10
                 }
               } = activity1

        assert %{
                 "height" => ^height,
                 "type" => "InternalTransferEvent",
                 "block_hash" => ^enc_mb_hash2,
                 "payload" => %{
                   "kind" => "fee_lock_name",
                   "amount" => 20
                 }
               } = activity2

        assert %{"prev" => prev_url, "data" => [activity3, activity4], "next" => nil} =
                 conn
                 |> with_store(store)
                 |> get(next_url)
                 |> json_response(200)

        assert %{
                 "height" => 398,
                 "type" => "InternalTransferEvent",
                 "payload" => %{"amount" => 30}
               } = activity3

        assert %{
                 "height" => 399,
                 "block_hash" => ^enc_kb_hash2,
                 "type" => "InternalTransferEvent",
                 "payload" => %{"kind" => "fee_lock_name", "amount" => 40}
               } = activity4

        assert %{"data" => ^data} =
                 conn |> with_store(store) |> get(prev_url) |> json_response(200)
      end
    end

    test "when it has both gen-based and tx-based events", %{conn: conn} do
      account_pk = TS.address(0)
      account = Enc.encode(:account_pubkey, account_pk)
      height1 = 397
      height2 = 398
      height3 = 399
      txi1 = 123
      kb_hash = TS.key_block_hash(0)
      txi2 = 456
      txi3 = 789
      tx1_hash = TS.tx_hash(0)
      tx2_hash = TS.tx_hash(1)
      kb_hash1 = TS.key_block_hash(0)
      kb_hash2 = TS.key_block_hash(1)
      mb_hash1 = TS.key_block_hash(0)
      mb_hash2 = TS.key_block_hash(1)
      contract_pk = <<100::256>>
      meta_info_aex9 = {"AE9Name", "AEXSymbol", 10}

      store =
        empty_store()
        |> Store.put(
          Model.TargetKindIntTransferTx,
          Model.target_kind_int_transfer_tx(index: {account_pk, "reward_dev", {height2, -1}, -1})
        )
        |> Store.put(
          Model.IntTransferTx,
          Model.int_transfer_tx(
            index: {{height2, -1}, "reward_dev", account_pk, -1},
            amount: 30
          )
        )
        |> Store.put(
          Model.Block,
          Model.block(index: {height2, -1}, hash: kb_hash, tx_index: txi2)
        )
        |> Store.put(
          Model.AexnTransfer,
          Model.aexn_transfer(
            index: {:aex9, account_pk, txi1, 1, nil, 1},
            contract_pk: contract_pk
          )
        )
        |> Store.put(Model.Tx, Model.tx(index: txi1, block_index: {height1, 0}, id: tx1_hash))
        |> Store.put(
          Model.AexnTransfer,
          Model.aexn_transfer(
            index: {:aex9, account_pk, txi3, 2, nil, 2},
            contract_pk: contract_pk
          )
        )
        |> Store.put(Model.Tx, Model.tx(index: txi3, block_index: {height3, 0}, id: tx2_hash))
        |> Store.put(Model.Block, Model.block(index: {height1, -1}, hash: kb_hash1))
        |> Store.put(Model.Block, Model.block(index: {height1, 0}, hash: mb_hash1))
        |> Store.put(Model.Block, Model.block(index: {height3, -1}, hash: kb_hash2))
        |> Store.put(Model.Block, Model.block(index: {height3, 0}, hash: mb_hash2))
        |> Store.put(
          Model.AexnContract,
          Model.aexn_contract(index: {:aex9, contract_pk}, meta_info: meta_info_aex9)
        )

      with_mocks [
        {Db, [:passthrough],
         [
           get_block_time: fn _block_hash ->
             456
           end
         ]}
      ] do
        assert %{
                 "prev" => nil,
                 "data" => [activity1],
                 "next" => next_url
               } =
                 conn
                 |> with_store(store)
                 |> get("/v3/accounts/#{account}/activities", direction: "forward", limit: 1)
                 |> json_response(200)

        assert %{"height" => ^height1, "type" => "Aex9TransferEvent"} = activity1

        assert %{
                 "data" => [activity2]
               } =
                 conn
                 |> with_store(store)
                 |> get(next_url)
                 |> json_response(200)

        assert %{"height" => ^height2, "type" => "InternalTransferEvent"} = activity2
      end
    end

    test "when it has both gen-based and tx-based events and scoping via tx", %{conn: conn} do
      account_pk = TS.address(0)
      account = Enc.encode(:account_pubkey, account_pk)
      height1 = 397
      height2 = 398
      height3 = 399
      txi1 = 123
      kb_hash = TS.key_block_hash(0)
      txi2 = 456
      txi3 = 789
      tx1_hash = TS.tx_hash(0)
      tx2_hash = TS.tx_hash(1)
      encoded_tx1_hash = Enc.encode(:tx_hash, tx1_hash)
      encoded_tx2_hash = Enc.encode(:tx_hash, tx2_hash)
      kb_hash1 = TS.key_block_hash(0)
      kb_hash2 = TS.key_block_hash(1)
      mb_hash1 = TS.key_block_hash(0)
      mb_hash2 = TS.key_block_hash(1)
      contract_pk = <<100::256>>
      meta_info_aex9 = {"AE9Name", "AEXSymbol", 10}

      store =
        empty_store()
        |> Store.put(
          Model.TargetKindIntTransferTx,
          Model.target_kind_int_transfer_tx(index: {account_pk, "reward_dev", {height2, -1}, -1})
        )
        |> Store.put(
          Model.IntTransferTx,
          Model.int_transfer_tx(
            index: {{height2, -1}, "reward_dev", account_pk, -1},
            amount: 30
          )
        )
        |> Store.put(
          Model.Block,
          Model.block(index: {height2, -1}, hash: kb_hash, tx_index: txi2)
        )
        |> Store.put(
          Model.AexnTransfer,
          Model.aexn_transfer(
            index: {:aex9, account_pk, txi1, 1, nil, 1},
            contract_pk: contract_pk
          )
        )
        |> Store.put(Model.Tx, Model.tx(index: txi1, block_index: {height1, 0}, id: tx1_hash))
        |> Store.put(
          Model.AexnTransfer,
          Model.aexn_transfer(
            index: {:aex9, account_pk, txi3, 2, nil, 2},
            contract_pk: contract_pk
          )
        )
        |> Store.put(Model.Tx, Model.tx(index: txi3, block_index: {height3, 0}, id: tx2_hash))
        |> Store.put(Model.Block, Model.block(index: {height1, -1}, hash: kb_hash1))
        |> Store.put(Model.Block, Model.block(index: {height1, 0}, hash: mb_hash1))
        |> Store.put(Model.Block, Model.block(index: {height3, -1}, hash: kb_hash2))
        |> Store.put(Model.Block, Model.block(index: {height3, 0}, hash: mb_hash2))
        |> Store.put(
          Model.AexnContract,
          Model.aexn_contract(index: {:aex9, contract_pk}, meta_info: meta_info_aex9)
        )

      with_mocks [
        {Db, [:passthrough],
         [
           get_block_time: fn _block_hash ->
             456
           end
         ]},
        {Txs, [:passthrough],
         [
           tx_hash_to_tx: fn
             _state, ^tx1_hash -> {:ok, Model.tx(index: txi1)}
             _state, ^tx2_hash -> {:ok, Model.tx(index: txi2)}
           end
         ]}
      ] do
        assert %{
                 "prev" => nil,
                 "data" => [activity1, activity2],
                 "next" => nil
               } =
                 conn
                 |> with_store(store)
                 |> get("/v3/accounts/#{account}/activities",
                   direction: "forward",
                   scope: "transaction:#{encoded_tx1_hash}-#{encoded_tx2_hash}"
                 )
                 |> json_response(200)

        assert %{"height" => ^height1, "type" => "Aex9TransferEvent"} = activity1
        assert %{"height" => ^height2, "type" => "InternalTransferEvent"} = activity2
      end
    end

    test "when it has both gen-based and tx-based int transfers", %{conn: conn} do
      account_pk = TS.address(0)
      account = Enc.encode(:account_pubkey, account_pk)
      height = 398
      [txi1, txi2, txi3] = [123, 456, 789]
      kb_hash1 = TS.key_block_hash(0)
      kb_hash2 = TS.key_block_hash(1)
      kb_hash3 = TS.key_block_hash(2)
      enc_kb_hash2 = Enc.encode(:key_block_hash, kb_hash2)
      mb_hash1 = TS.micro_block_hash(0)
      enc_mb_hash1 = Enc.encode(:micro_block_hash, mb_hash1)
      mb_hash2 = TS.micro_block_hash(1)
      enc_mb_hash2 = Enc.encode(:micro_block_hash, mb_hash2)
      mb_hash3 = TS.micro_block_hash(2)
      enc_mb_hash3 = Enc.encode(:micro_block_hash, mb_hash3)

      store =
        empty_store()
        |> Store.put(
          Model.TargetKindIntTransferTx,
          Model.target_kind_int_transfer_tx(
            index: {account_pk, "reward_oracle", {height, {txi1, -1}}, {txi1, -1}}
          )
        )
        |> Store.put(
          Model.IntTransferTx,
          Model.int_transfer_tx(
            index: {{height, {txi1, -1}}, "reward_oracle", account_pk, {txi1, -1}},
            amount: 10
          )
        )
        |> Store.put(Model.Tx, Model.tx(index: txi1, block_index: {height, 0}, id: "hash1"))
        |> Store.put(
          Model.TargetKindIntTransferTx,
          Model.target_kind_int_transfer_tx(
            index: {account_pk, "fee_lock_name", {height, {txi2, -1}}, {txi2, -1}}
          )
        )
        |> Store.put(
          Model.IntTransferTx,
          Model.int_transfer_tx(
            index: {{height, {txi2, -1}}, "fee_lock_name", account_pk, {txi2, -1}},
            amount: 20
          )
        )
        |> Store.put(Model.Tx, Model.tx(index: txi2, block_index: {height, 1}, id: "hash2"))
        |> Store.put(
          Model.TargetKindIntTransferTx,
          Model.target_kind_int_transfer_tx(
            index: {account_pk, "reward_dev", {height + 1, -1}, -1}
          )
        )
        |> Store.put(
          Model.IntTransferTx,
          Model.int_transfer_tx(
            index: {{height + 1, -1}, "reward_dev", account_pk, -1},
            amount: 30
          )
        )
        |> Store.put(
          Model.TargetKindIntTransferTx,
          Model.target_kind_int_transfer_tx(
            index: {account_pk, "fee_spend_name", {height + 2, {txi3, -1}}, {txi3, -1}}
          )
        )
        |> Store.put(
          Model.IntTransferTx,
          Model.int_transfer_tx(
            index: {{height + 2, {txi3, -1}}, "fee_spend_name", account_pk, {txi3, -1}},
            amount: 40
          )
        )
        |> Store.put(Model.Tx, Model.tx(index: txi3, block_index: {height + 2, 0}, id: "hash3"))
        |> Store.put(
          Model.Block,
          Model.block(index: {height, -1}, hash: kb_hash1, tx_index: txi1)
        )
        |> Store.put(
          Model.Block,
          Model.block(index: {height + 1, -1}, hash: kb_hash2, tx_index: txi2)
        )
        |> Store.put(
          Model.Block,
          Model.block(index: {height + 2, -1}, hash: kb_hash3, tx_index: txi3)
        )
        |> Store.put(Model.Block, Model.block(index: {height, 0}, hash: mb_hash1, tx_index: txi1))
        |> Store.put(Model.Block, Model.block(index: {height, 1}, hash: mb_hash2, tx_index: txi2))
        |> Store.put(
          Model.Block,
          Model.block(index: {height + 2, 0}, hash: mb_hash3, tx_index: txi3)
        )

      with_mocks [
        {Db, [:passthrough],
         [
           get_block_time: fn _block_hash ->
             456
           end
         ]}
      ] do
        assert %{
                 "prev" => nil,
                 "data" => [activity1, activity2, activity3] = data,
                 "next" => next_url
               } =
                 conn
                 |> with_store(store)
                 |> get("/v3/accounts/#{account}/activities", direction: "forward", limit: 3)
                 |> json_response(200)

        assert %{
                 "height" => ^height,
                 "type" => "InternalTransferEvent",
                 "block_hash" => ^enc_mb_hash1,
                 "payload" => %{
                   "kind" => "reward_oracle",
                   "amount" => 10
                 }
               } = activity1

        assert %{
                 "height" => ^height,
                 "type" => "InternalTransferEvent",
                 "block_hash" => ^enc_mb_hash2,
                 "payload" => %{
                   "kind" => "fee_lock_name",
                   "amount" => 20
                 }
               } = activity2

        assert %{
                 "height" => 399,
                 "type" => "InternalTransferEvent",
                 "block_hash" => ^enc_kb_hash2,
                 "payload" => %{
                   "kind" => "reward_dev",
                   "amount" => 30
                 }
               } = activity3

        assert %{"prev" => prev_url, "data" => [activity4], "next" => nil} =
                 conn
                 |> with_store(store)
                 |> get(next_url)
                 |> json_response(200)

        assert %{
                 "height" => 400,
                 "type" => "InternalTransferEvent",
                 "block_hash" => ^enc_mb_hash3,
                 "payload" => %{"kind" => "fee_spend_name", "amount" => 40}
               } = activity4

        assert %{"data" => ^data} =
                 conn |> with_store(store) |> get(prev_url) |> json_response(200)
      end
    end

    test "when activities contain aexn tokens, it returns them as AexnEvent", %{conn: conn} do
      account_pk = TS.address(0)
      account = Enc.encode(:account_pubkey, account_pk)
      another_account_pk = TS.address(1)
      another_account = Enc.encode(:account_pubkey, another_account_pk)
      height1 = 398
      height2 = 399
      txi1 = 123
      txi2 = 456
      txi3 = 789
      tx1_hash = TS.tx_hash(0)
      tx2_hash = TS.tx_hash(1)
      tx3_hash = TS.tx_hash(2)
      tx1_encoded = Enc.encode(:tx_hash, tx1_hash)
      tx2_encoded = Enc.encode(:tx_hash, tx2_hash)
      kb_hash1 = TS.key_block_hash(0)
      kb_hash2 = TS.key_block_hash(1)
      mb_hash1 = TS.key_block_hash(0)
      enc_mb_hash1 = Enc.encode(:micro_block_hash, mb_hash1)
      mb_hash2 = TS.key_block_hash(1)
      enc_mb_hash2 = Enc.encode(:micro_block_hash, mb_hash2)
      contract_pk = <<100::256>>
      meta_info_aex9 = {"AE9Name", "AEXSymbol", 10}
      meta_info_aex141 = {"AE141Name", "AEXSymbol", "http://foo.com", 10}

      store =
        empty_store()
        |> Store.put(
          Model.AexnTransfer,
          Model.aexn_transfer(
            index: {:aex9, account_pk, txi1, 1, another_account_pk, 1},
            contract_pk: contract_pk
          )
        )
        |> Store.put(Model.Tx, Model.tx(index: txi1, block_index: {height1, 0}, id: tx1_hash))
        |> Store.put(
          Model.RevAexnTransfer,
          Model.aexn_transfer(
            index: {:aex141, account_pk, txi2, 2, another_account_pk, 2},
            contract_pk: contract_pk
          )
        )
        |> Store.put(
          Model.AexnTransfer,
          Model.aexn_transfer(
            index: {:aex141, another_account_pk, txi2, 2, account_pk, 2},
            contract_pk: contract_pk
          )
        )
        |> Store.put(Model.Tx, Model.tx(index: txi2, block_index: {height2, 0}, id: tx2_hash))
        |> Store.put(
          Model.RevAexnTransfer,
          Model.aexn_transfer(
            index: {:aex9, account_pk, txi3, 3, another_account_pk, 3},
            contract_pk: contract_pk
          )
        )
        |> Store.put(
          Model.AexnTransfer,
          Model.aexn_transfer(
            index: {:aex9, another_account_pk, txi3, 3, account_pk, 3},
            contract_pk: contract_pk
          )
        )
        |> Store.put(Model.Tx, Model.tx(index: txi3, block_index: {height2, 0}, id: tx3_hash))
        |> Store.put(Model.Block, Model.block(index: {height1, -1}, hash: kb_hash1))
        |> Store.put(Model.Block, Model.block(index: {height1, 0}, hash: mb_hash1))
        |> Store.put(Model.Block, Model.block(index: {height2, -1}, hash: kb_hash2))
        |> Store.put(Model.Block, Model.block(index: {height2, 0}, hash: mb_hash2))
        |> Store.put(
          Model.AexnContract,
          Model.aexn_contract(index: {:aex9, contract_pk}, meta_info: meta_info_aex9)
        )
        |> Store.put(
          Model.AexnContract,
          Model.aexn_contract(index: {:aex141, contract_pk}, meta_info: meta_info_aex141)
        )

      with_mocks [
        {Db, [:passthrough],
         [
           get_block_time: fn _block_hash ->
             456
           end
         ]}
      ] do
        assert %{"prev" => nil, "data" => [activity1, activity2], "next" => next_url} =
                 conn
                 |> with_store(store)
                 |> get("/v3/accounts/#{account}/activities", direction: "forward", limit: 2)
                 |> json_response(200)

        assert %{
                 "height" => ^height1,
                 "type" => "Aex9TransferEvent",
                 "block_hash" => ^enc_mb_hash1,
                 "payload" => %{
                   "amount" => 1,
                   "log_idx" => 1,
                   "sender_id" => ^account,
                   "recipient_id" => ^another_account,
                   "tx_hash" => ^tx1_encoded
                 }
               } = activity1

        assert %{
                 "height" => ^height2,
                 "type" => "Aex141TransferEvent",
                 "block_hash" => ^enc_mb_hash2,
                 "payload" => %{
                   "sender_id" => ^another_account,
                   "recipient_id" => ^account,
                   "token_id" => 2,
                   "log_idx" => 2,
                   "tx_hash" => ^tx2_encoded
                 }
               } = activity2

        assert %URI{query: query} = URI.parse(next_url)

        assert %{"cursor" => _cursor, "direction" => "forward", "limit" => "2"} =
                 URI.decode_query(query)
      end
    end

    test "when activities contain aexn tokens with nil for second pk", %{conn: conn} do
      account_pk = TS.address(0)
      account = Enc.encode(:account_pubkey, account_pk)
      another_account_pk = TS.address(1)
      height1 = 398
      height2 = 399
      txi1 = 123
      txi2 = 456
      tx1_hash = TS.tx_hash(0)
      tx2_hash = TS.tx_hash(1)
      kb_hash1 = TS.key_block_hash(0)
      kb_hash2 = TS.key_block_hash(1)
      mb_hash1 = TS.key_block_hash(0)
      mb_hash2 = TS.key_block_hash(1)
      contract_pk = <<100::256>>
      meta_info_aex9 = {"AE9Name", "AEXSymbol", 10}

      store =
        empty_store()
        |> Store.put(
          Model.AexnTransfer,
          Model.aexn_transfer(
            index: {:aex9, account_pk, txi1, 1, another_account_pk, 1},
            contract_pk: contract_pk
          )
        )
        |> Store.put(Model.Tx, Model.tx(index: txi1, block_index: {height1, 0}, id: tx1_hash))
        |> Store.put(
          Model.RevAexnTransfer,
          Model.aexn_transfer(
            index: {:aex9, another_account_pk, txi1, 2, account_pk, 2},
            contract_pk: contract_pk
          )
        )
        |> Store.put(
          Model.AexnTransfer,
          Model.aexn_transfer(
            index: {:aex9, account_pk, txi2, 2, nil, 2},
            contract_pk: contract_pk
          )
        )
        |> Store.put(Model.Tx, Model.tx(index: txi2, block_index: {height2, 0}, id: tx2_hash))
        |> Store.put(Model.Block, Model.block(index: {height1, -1}, hash: kb_hash1))
        |> Store.put(Model.Block, Model.block(index: {height1, 0}, hash: mb_hash1))
        |> Store.put(Model.Block, Model.block(index: {height2, -1}, hash: kb_hash2))
        |> Store.put(Model.Block, Model.block(index: {height2, 0}, hash: mb_hash2))
        |> Store.put(
          Model.AexnContract,
          Model.aexn_contract(index: {:aex9, contract_pk}, meta_info: meta_info_aex9)
        )

      with_mocks [
        {Db, [:passthrough],
         [
           get_block_time: fn _block_hash ->
             456
           end
         ]}
      ] do
        assert %{"prev" => nil, "data" => [_activity], "next" => next_url} =
                 conn
                 |> with_store(store)
                 |> get("/v3/accounts/#{account}/activities", direction: "forward", limit: 1)
                 |> json_response(200)

        assert %{"data" => [_activity]} =
                 conn
                 |> with_store(store)
                 |> get(next_url, direction: "forward", limit: 1)
                 |> json_response(200)
      end
    end

    test "when there are two different activities with the same txi", %{conn: conn} do
      contract_pk = TS.address(0)
      account_pk = TS.address(1)
      account_id = :aeser_id.create(:account, account_pk)
      height = 398
      mbi = 2
      create_txi = 4
      kb_hash = TS.key_block_hash(0)
      mb_hash = TS.micro_block_hash(0)

      {:ok, aetx} =
        :aec_spend_tx.new(%{
          sender_id: account_id,
          recipient_id: account_id,
          amount: 2,
          fee: 3,
          nonce: 4,
          payload: ""
        })

      {:spend_tx, tx} = :aetx.specialize_type(aetx)

      next_account_pk = TS.address(1)
      account = Enc.encode(:account_pubkey, account_pk)
      decoded_tx_hash1 = TS.tx_hash(0)
      decoded_tx_hash2 = TS.tx_hash(1)

      store =
        empty_store()
        |> Store.put(Model.Field, Model.field(index: {:contract_call_tx, 1, account_pk, 1}))
        |> Store.put(
          Model.Tx,
          Model.tx(index: 1, block_index: {height, mbi}, id: decoded_tx_hash1)
        )
        |> Store.put(Model.Field, Model.field(index: {:contract_call_tx, 2, account_pk, 1}))
        |> Store.put(Model.Field, Model.field(index: {:contract_call_tx, 1, account_pk, 2}))
        |> Store.put(
          Model.Tx,
          Model.tx(index: 2, block_index: {height, mbi}, id: decoded_tx_hash2)
        )
        |> Store.put(
          Model.Field,
          Model.field(index: {:contract_create_tx, nil, next_account_pk, 4})
        )
        |> Store.put(Model.Block, Model.block(index: {height, -1}, hash: kb_hash))
        |> Store.put(Model.Block, Model.block(index: {height, mbi}, hash: mb_hash))
        |> Store.put(
          Model.Field,
          Model.field(index: {:contract_create_tx, nil, contract_pk, create_txi})
        )
        |> Store.put(
          Model.GrpIntContractCall,
          Model.grp_int_contract_call(index: {create_txi, 1, 0})
        )
        |> Store.put(Model.IntContractCall, Model.int_contract_call(index: {1, 0}))
        |> Store.put(
          Model.GrpIntContractCall,
          Model.grp_int_contract_call(index: {create_txi, 1, 1})
        )
        |> Store.put(Model.IntContractCall, Model.int_contract_call(index: {1, 1}))
        |> Store.put(Model.Tx, Model.tx(index: 3, block_index: {height, mbi}, id: "hash1"))
        |> Store.put(
          Model.GrpIntContractCall,
          Model.grp_int_contract_call(index: {create_txi, 2, 0})
        )
        |> Store.put(Model.IntContractCall, Model.int_contract_call(index: {2, 0}))
        |> Store.put(
          Model.GrpIntContractCall,
          Model.grp_int_contract_call(index: {create_txi, 2, 1})
        )
        |> Store.put(Model.IntContractCall, Model.int_contract_call(index: {2, 1}))
        |> Store.put(Model.Tx, Model.tx(index: 4, block_index: {height, mbi}, id: "hash2"))
        |> Store.put(Model.Block, Model.block(index: {height, -1}, hash: kb_hash))
        |> Store.put(Model.Block, Model.block(index: {height, mbi}, hash: mb_hash))

      with_mocks [
        {Db, [],
         [
           get_tx_data: fn _tx_hash ->
             {"", :spend_tx, aetx, tx}
           end,
           get_block_time: fn _block_hash ->
             456
           end
         ]},
        {:aec_db, [], [get_header: fn _block_hash -> :header end]},
        {:aetx_sign, [], [serialize_for_client: fn :header, _aetx -> %{} end]},
        {Format, [],
         [to_map: fn _state, _record, _tab -> %{} end, to_map: fn _state, _record -> %{} end]}
      ] do
        assert %{"prev" => nil, "data" => [tx1], "next" => next_url} =
                 conn
                 |> with_store(store)
                 |> get("/v3/accounts/#{account}/activities", limit: 1)
                 |> json_response(200)

        assert %{
                 "type" => "ContractCallTxEvent"
               } = tx1

        assert %{"data" => [tx2], "prev" => prev_url} =
                 conn
                 |> with_store(store)
                 |> get(next_url)
                 |> json_response(200)

        assert tx1 != tx2

        assert %{
                 "type" => "InternalContractCallEvent"
               } = tx2

        assert %{"data" => [tx3]} =
                 conn
                 |> with_store(store)
                 |> get(prev_url)
                 |> json_response(200)

        assert tx3 == tx1
      end
    end

    test "when backwards and when activities contain aexn tokens, it returns them as AexnEvent",
         %{conn: conn} do
      account_pk = TS.address(0)
      account = Enc.encode(:account_pubkey, account_pk)
      another_account_pk = TS.address(1)
      another_account = Enc.encode(:account_pubkey, another_account_pk)
      height1 = 398
      height2 = 399
      txi1 = 123
      txi2 = 456
      txi3 = 789
      kb_hash1 = TS.key_block_hash(0)
      kb_hash2 = TS.key_block_hash(1)
      mb_hash1 = TS.micro_block_hash(0)
      enc_mb_hash1 = Enc.encode(:micro_block_hash, mb_hash1)
      mb_hash2 = TS.micro_block_hash(1)
      enc_mb_hash2 = Enc.encode(:micro_block_hash, mb_hash2)
      contract_pk = <<100::256>>
      meta_info_aex9 = {"AEx9Name", "AEXSymbol", 10}
      meta_info_aex141 = {"AEx141Name", "AEXSymbol", "http://foo.com", 10}

      store =
        empty_store()
        |> Store.put(
          Model.AexnTransfer,
          Model.aexn_transfer(
            index: {:aex9, account_pk, txi1, 1, another_account_pk, 1},
            contract_pk: contract_pk
          )
        )
        |> Store.put(Model.Tx, Model.tx(index: txi1, block_index: {height1, 0}, id: "hash1"))
        |> Store.put(
          Model.RevAexnTransfer,
          Model.aexn_transfer(
            index: {:aex141, account_pk, txi2, 2, another_account_pk, 2},
            contract_pk: contract_pk
          )
        )
        |> Store.put(
          Model.AexnTransfer,
          Model.aexn_transfer(
            index: {:aex141, another_account_pk, txi2, 2, account_pk, 2},
            contract_pk: contract_pk
          )
        )
        |> Store.put(Model.Tx, Model.tx(index: txi2, block_index: {height2, 0}, id: "hash2"))
        |> Store.put(
          Model.RevAexnTransfer,
          Model.aexn_transfer(
            index: {:aex9, account_pk, txi3, 3, another_account_pk, 3},
            contract_pk: contract_pk
          )
        )
        |> Store.put(
          Model.AexnTransfer,
          Model.aexn_transfer(
            index: {:aex9, another_account_pk, txi3, 3, account_pk, 3},
            contract_pk: contract_pk
          )
        )
        |> Store.put(Model.Tx, Model.tx(index: txi3, block_index: {height2, 0}, id: "hash3"))
        |> Store.put(Model.Block, Model.block(index: {height1, -1}, hash: kb_hash1))
        |> Store.put(Model.Block, Model.block(index: {height1, 0}, hash: mb_hash1))
        |> Store.put(Model.Block, Model.block(index: {height2, -1}, hash: kb_hash2))
        |> Store.put(Model.Block, Model.block(index: {height2, 0}, hash: mb_hash2))
        |> Store.put(
          Model.AexnContract,
          Model.aexn_contract(index: {:aex9, contract_pk}, meta_info: meta_info_aex9)
        )
        |> Store.put(
          Model.AexnContract,
          Model.aexn_contract(index: {:aex141, contract_pk}, meta_info: meta_info_aex141)
        )

      with_mocks [
        {Db, [:passthrough],
         [
           get_block_time: fn _block_hash ->
             456
           end
         ]}
      ] do
        assert %{"prev" => nil, "data" => [activity1, activity2], "next" => next_url} =
                 conn
                 |> with_store(store)
                 |> get("/v3/accounts/#{account}/activities", limit: 2)
                 |> json_response(200)

        assert %{
                 "height" => ^height2,
                 "block_hash" => ^enc_mb_hash2,
                 "type" => "Aex9TransferEvent",
                 "payload" => %{
                   "sender_id" => ^another_account,
                   "recipient_id" => ^account,
                   "amount" => 3,
                   "log_idx" => 3
                 }
               } = activity1

        assert %{
                 "height" => ^height2,
                 "block_hash" => ^enc_mb_hash2,
                 "type" => "Aex141TransferEvent",
                 "payload" => %{
                   "sender_id" => ^another_account,
                   "recipient_id" => ^account,
                   "token_id" => 2,
                   "log_idx" => 2
                 }
               } = activity2

        assert %{"prev" => prev_url, "data" => [activity3], "next" => nil} =
                 conn
                 |> with_store(store)
                 |> get(next_url)
                 |> json_response(200)

        assert %{
                 "height" => ^height1,
                 "block_hash" => ^enc_mb_hash1,
                 "type" => "Aex9TransferEvent",
                 "payload" => %{
                   "sender_id" => ^account,
                   "recipient_id" => ^another_account,
                   "amount" => 1,
                   "log_idx" => 1
                 }
               } = activity3

        refute is_nil(prev_url)
      end
    end

    test "when the account is a name hash, it includes all the name claims", %{conn: conn} do
      plain_name = "asd.chain"
      name_hash = :aens_hash.name_hash(plain_name)
      height1 = 398
      height2 = 399
      txi1 = 123
      txi2 = 456
      txi3 = 789
      encoded_name_hash = Enc.encode(:name, name_hash)
      account_pk = TS.address(0)
      account = Enc.encode(:account_pubkey, account_pk)
      account_id = :aeser_id.create(:account, account_pk)
      tx_hash1 = TS.tx_hash(0)
      tx_hash2 = TS.tx_hash(1)
      tx_hash3 = TS.tx_hash(2)
      encoded_tx_hash1 = Enc.encode(:tx_hash, tx_hash1)
      encoded_tx_hash2 = Enc.encode(:tx_hash, tx_hash2)
      encoded_tx_hash3 = Enc.encode(:tx_hash, tx_hash3)
      kb_hash1 = TS.key_block_hash(0)
      kb_hash2 = TS.key_block_hash(1)
      mb_hash1 = TS.micro_block_hash(0)
      mb_hash2 = TS.micro_block_hash(1)
      enc_mb_hash1 = Enc.encode(:micro_block_hash, mb_hash1)
      enc_mb_hash2 = Enc.encode(:micro_block_hash, mb_hash2)

      {:ok, aetx1} =
        :aens_claim_tx.new(%{
          account_id: account_id,
          nonce: 111,
          name: plain_name,
          name_salt: 1_111,
          name_fee: 11_111,
          fee: 111_111,
          ttl: 11_111_111
        })

      {:name_claim_tx, tx1} = :aetx.specialize_type(aetx1)

      {:ok, aetx2} =
        :aens_claim_tx.new(%{
          account_id: account_id,
          nonce: 222,
          name: plain_name,
          name_salt: 2_222,
          name_fee: 22_222,
          fee: 222_222,
          ttl: 2_222_222
        })

      {:name_claim_tx, tx2} = :aetx.specialize_type(aetx2)

      {:ok, aetx3} =
        :aens_claim_tx.new(%{
          account_id: account_id,
          nonce: 333,
          name: plain_name,
          name_salt: 3_333,
          name_fee: 33_333,
          fee: 333_333,
          ttl: 3_333_333
        })

      {:name_claim_tx, tx3} = :aetx.specialize_type(aetx3)

      name = Model.name(index: plain_name, active: height2)

      store =
        empty_store()
        |> Store.put(Model.PlainName, Model.plain_name(index: name_hash, value: plain_name))
        |> Store.put(Model.ActiveName, name)
        |> Store.put(
          Model.Tx,
          Model.tx(index: txi1, block_index: {height1, 0}, id: tx_hash1, time: 10)
        )
        |> Store.put(
          Model.Tx,
          Model.tx(index: txi2, block_index: {height2, 0}, id: tx_hash2, time: 20)
        )
        |> Store.put(
          Model.Tx,
          Model.tx(index: txi3, block_index: {height2, 0}, id: tx_hash3, time: 30)
        )
        |> Store.put(Model.Block, Model.block(index: {height1, 0}, hash: mb_hash1))
        |> Store.put(Model.Block, Model.block(index: {height2, 0}, hash: mb_hash2))
        |> Store.put(Model.Block, Model.block(index: {height1, -1}, hash: kb_hash1))
        |> Store.put(Model.Block, Model.block(index: {height2, -1}, hash: kb_hash2))
        |> Store.put(Model.NameClaim, Model.name_claim(index: {plain_name, height2, {txi3, -1}}))
        |> Store.put(Model.NameClaim, Model.name_claim(index: {plain_name, height2, {txi2, -1}}))
        |> Store.put(Model.NameClaim, Model.name_claim(index: {plain_name, height1, {txi1, -1}}))

      with_mocks [
        {Db, [],
         [
           get_tx_data: fn
             ^tx_hash1 ->
               {"", :name_claim_tx, :aetx_sign.new(aetx1, []), tx1}

             ^tx_hash2 ->
               {"", :name_claim_tx, :aetx_sign.new(aetx2, []), tx2}

             ^tx_hash3 ->
               {"", :name_claim_tx, :aetx_sign.new(aetx3, []), tx3}
           end,
           get_block_time: fn
             ^mb_hash2 -> 456
             ^mb_hash1 -> 123
           end
         ]}
      ] do
        assert %{"prev" => nil, "data" => [activity3, activity2] = data1, "next" => next_url} =
                 conn
                 |> with_store(store)
                 |> get("/v3/accounts/#{encoded_name_hash}/activities", limit: 2)
                 |> json_response(200)

        assert %{
                 "height" => ^height2,
                 "type" => "NameClaimEvent",
                 "block_hash" => ^enc_mb_hash2,
                 "block_time" => 456,
                 "payload" => %{
                   "source_tx_hash" => ^encoded_tx_hash3,
                   "source_tx_type" => "NameClaimTx",
                   "micro_time" => 30,
                   "tx" => %{
                     "account_id" => ^account,
                     "fee" => 333_333,
                     "name" => ^plain_name,
                     "name_fee" => 33_333,
                     "name_salt" => 3_333,
                     "nonce" => 333,
                     "ttl" => 3_333_333
                   }
                 }
               } = activity3

        assert %{
                 "height" => ^height2,
                 "type" => "NameClaimEvent",
                 "block_hash" => ^enc_mb_hash2,
                 "block_time" => 456,
                 "payload" => %{
                   "source_tx_hash" => ^encoded_tx_hash2,
                   "source_tx_type" => "NameClaimTx",
                   "micro_time" => 20,
                   "tx" => %{
                     "account_id" => ^account,
                     "fee" => 222_222,
                     "name" => ^plain_name,
                     "name_fee" => 22_222,
                     "name_salt" => 2_222,
                     "nonce" => 222,
                     "ttl" => 2_222_222
                   }
                 }
               } = activity2

        assert %{"prev" => prev_url, "data" => [activity1], "next" => nil} =
                 conn
                 |> with_store(store)
                 |> get(next_url)
                 |> json_response(200)

        assert %{
                 "height" => ^height1,
                 "type" => "NameClaimEvent",
                 "block_hash" => ^enc_mb_hash1,
                 "block_time" => 123,
                 "payload" => %{
                   "source_tx_hash" => ^encoded_tx_hash1,
                   "source_tx_type" => "NameClaimTx",
                   "micro_time" => 10,
                   "tx" => %{
                     "account_id" => ^account,
                     "fee" => 111_111,
                     "name" => ^plain_name,
                     "name_fee" => 11_111,
                     "name_salt" => 1_111,
                     "nonce" => 111,
                     "ttl" => 11_111_111
                   }
                 }
               } = activity1

        refute is_nil(prev_url)

        assert %{"data" => ^data1} =
                 conn
                 |> with_store(store)
                 |> get(prev_url)
                 |> json_response(200)
      end
    end

    test "when the account is invalid, it returns an error", %{conn: conn} do
      invalid_account = "ak_foo"
      error_msg = "invalid id: #{invalid_account}"

      assert %{"error" => ^error_msg} =
               conn
               |> get("/v3/accounts/#{invalid_account}/activities")
               |> json_response(400)
    end

    test "when cursor is invalid, it returns an error", %{conn: conn} do
      account_pk = TS.address(0)
      account = Enc.encode(:account_pubkey, account_pk)
      invalid_cursor = "1290318-aa-bb"
      error_msg = "invalid cursor: #{invalid_cursor}"

      assert %{"error" => ^error_msg} =
               conn
               |> get("/v3/accounts/#{account}/activities", cursor: invalid_cursor)
               |> json_response(400)
    end

    test "when scoping by txi, it returns an error", %{conn: conn} do
      account_pk = TS.address(0)
      account = Enc.encode(:account_pubkey, account_pk)
      error_msg = "invalid scope: txi"

      assert %{"error" => ^error_msg} =
               conn
               |> get("/v3/accounts/#{account}/activities", scope: "txi:1-2")
               |> json_response(400)
    end

    test "when ownership_only param given, it returns owned by activities", %{conn: conn} do
      account_pk = TS.address(0)
      next_account_pk = TS.address(1)
      contract_pk = TS.address(2)
      account = Enc.encode(:account_pubkey, account_pk)
      account_id = :aeser_id.create(:account, account_pk)
      next_account_id = :aeser_id.create(:account, next_account_pk)
      contract_id = :aeser_id.create(:contract, contract_pk)
      height = 398
      mbi = 2
      kb_hash = TS.key_block_hash(0)
      mb_hash = TS.micro_block_hash(0)
      enc_mb_hash = Enc.encode(:micro_block_hash, mb_hash)
      meta_info = {"AEXName", "AEXSymbol", 10}

      {:ok, contract_call1_aetx} =
        :aect_call_tx.new(%{
          caller_id: account_id,
          nonce: 2,
          contract_id: contract_id,
          abi_version: 2,
          fee: 1,
          amount: 1,
          gas: 1,
          gas_price: 1,
          call_data: ""
        })

      {:contract_call_tx, contract_call1_tx} = :aetx.specialize_type(contract_call1_aetx)
      contract_call1_signed_tx = :aetx_sign.new(contract_call1_aetx, [])

      {:ok, spend1_aetx} =
        :aec_spend_tx.new(%{
          sender_id: next_account_id,
          recipient_id: account_id,
          amount: 2,
          fee: 3,
          nonce: 4,
          payload: ""
        })

      {:spend_tx, spend1_tx} = :aetx.specialize_type(spend1_aetx)
      spend1_signed_tx = :aetx_sign.new(spend1_aetx, [])

      {:ok, contract_call4_aetx} =
        :aect_call_tx.new(%{
          caller_id: account_id,
          nonce: 2,
          contract_id: contract_id,
          abi_version: 2,
          fee: 1,
          amount: 1,
          gas: 1,
          gas_price: 1,
          call_data: ""
        })

      {:contract_call_tx, contract_call4_tx} = :aetx.specialize_type(contract_call4_aetx)
      contract_call4_signed_tx = :aetx_sign.new(contract_call4_aetx, [])

      store =
        empty_store()
        |> Store.put(Model.Field, Model.field(index: {:contract_call_tx, 1, account_pk, 1}))
        |> Store.put(Model.Tx, Model.tx(index: 1, block_index: {height, mbi}, id: "tx-hash1"))
        |> Store.put(Model.Field, Model.field(index: {:spend_tx, 1, account_pk, 2}))
        |> Store.put(Model.Tx, Model.tx(index: 2, block_index: {height, mbi}, id: "tx-hash2"))
        |> Store.put(
          Model.Field,
          Model.field(index: {:contract_create_tx, nil, next_account_pk, 4})
        )
        |> Store.put(Model.Field, Model.field(index: {:contract_call_tx, 1, account_pk, 4}))
        |> Store.put(Model.Block, Model.block(index: {height, -1}, hash: kb_hash))
        |> Store.put(Model.Block, Model.block(index: {height, mbi}, hash: mb_hash))
        |> Store.put(
          Model.AexnTransfer,
          Model.aexn_transfer(
            index: {:aex9, account_pk, 4, 1, next_account_pk, 1},
            contract_pk: contract_pk
          )
        )
        |> Store.put(Model.Tx, Model.tx(index: 4, block_index: {height, mbi}, id: "tx-hash4"))
        |> Store.put(
          # Skipped
          Model.RevAexnTransfer,
          Model.aexn_transfer(
            index: {:aex141, account_pk, 5, 2, next_account_pk, 2},
            contract_pk: contract_pk
          )
        )
        |> Store.put(
          Model.AexnTransfer,
          Model.aexn_transfer(
            index: {:aex141, next_account_pk, 5, 2, account_pk, 2},
            contract_pk: contract_pk
          )
        )
        |> Store.put(Model.Tx, Model.tx(index: 5, block_index: {height, mbi}, id: "tx-hash5"))
        |> Store.put(
          # Skipped
          Model.TargetKindIntTransferTx,
          Model.target_kind_int_transfer_tx(index: {account_pk, "reward_oracle", {height, 6}, 6})
        )
        |> Store.put(
          Model.AexnContract,
          Model.aexn_contract(index: {:aex9, contract_pk}, meta_info: meta_info)
        )

      with_mocks [
        {Db, [:passthrough],
         [
           get_tx_data: fn
             "tx-hash1" -> {"", :contract_call_tx, contract_call1_signed_tx, contract_call1_tx}
             "tx-hash2" -> {"", :spend_tx, spend1_signed_tx, spend1_tx}
             "tx-hash4" -> {"", :contract_call_tx, contract_call4_signed_tx, contract_call4_tx}
           end,
           get_block_time: fn _block_hash ->
             456
           end
         ]},
        {DbContract, [],
         [
           call_info: fn _state, _contract_pk, _txi -> :not_found end,
           call_fun_arg_res: fn _state, ^contract_pk, _txi ->
             %{
               function: "fun",
               arguments: [],
               result: :ok,
               return: :ok
             }
           end,
           get_aexn_type: fn _state, ^contract_pk -> :aex9 end
         ]},
        {Contract, [:passthrough],
         call_rec: fn _signed_tx, ^contract_pk, _block_hash -> {:error, :nocallrec} end},
        {:aec_db, [], [get_header: fn _block_hash -> :header end]},
        {:aetx_sign, [:passthrough],
         [
           serialize_for_client: fn :header, signed_tx ->
             aetx = :aetx_sign.tx(signed_tx)
             {mod, tx_rec} = :aetx.specialize_callback(aetx)
             %{"tx" => mod.for_client(tx_rec)}
           end
         ]}
      ] do
        assert %{"prev" => nil, "data" => [tx1, tx2, tx3, tx4], "next" => _next_url} =
                 conn
                 |> with_store(store)
                 |> get("/v3/accounts/#{account}/activities", owned_only: 1, direction: "forward")
                 |> json_response(200)

        assert %{
                 "height" => ^height,
                 "block_hash" => ^enc_mb_hash,
                 "block_time" => 456,
                 "type" => "ContractCallTxEvent",
                 "payload" => %{"tx" => %{"aexn_type" => "aex9"}}
               } = tx1

        assert %{
                 "height" => ^height,
                 "block_hash" => ^enc_mb_hash,
                 "type" => "SpendTxEvent",
                 "payload" => %{}
               } = tx2

        assert %{
                 "height" => ^height,
                 "type" => "ContractCallTxEvent",
                 "payload" => %{"tx" => %{"aexn_type" => "aex9"}}
               } = tx3

        assert %{
                 "height" => ^height,
                 "block_hash" => ^enc_mb_hash,
                 "type" => "Aex9TransferEvent",
                 "payload" => %{"amount" => 1}
               } = tx4
      end
    end

    test "when ownership_only param given, it returns the aexn transfers of calls and creates made by the account",
         %{conn: conn} do
      account_pk = TS.address(0)
      other_pk = TS.address(1)
      contract_pk = TS.address(2)
      account = Enc.encode(:account_pubkey, account_pk)
      inner_pos = Fields.field_pos_mask(:paying_for_tx, 1)
      height = 398
      mbi = 2

      # {txi, fields, inner types, sender, recipient}
      transfers = [
        # paying_for paid by someone else around a call by the account
        {1, [{:paying_for_tx, 1, other_pk}, {:paying_for_tx, inner_pos, account_pk}],
         [:contract_call_tx], account_pk, other_pk},
        # ga_meta around a call by the account, which receives the tokens
        {2, [{:ga_meta_tx, 1, account_pk}, {:ga_meta_tx, inner_pos, account_pk}],
         [:contract_call_tx], other_pk, account_pk},
        # ga_meta around paying_for paid by the account for a call by someone else
        {3,
         [
           {:ga_meta_tx, 1, account_pk},
           {:ga_meta_tx, inner_pos, account_pk},
           {:paying_for_tx, inner_pos, other_pk}
         ], [:paying_for_tx, :contract_call_tx], account_pk, other_pk},
        # call by someone else
        {4, [{:contract_call_tx, 1, other_pk}], [], other_pk, account_pk},
        # ga_meta around paying_for paid by someone else for a call by the account
        {5, [{:ga_meta_tx, inner_pos, other_pk}, {:paying_for_tx, inner_pos, account_pk}],
         [:paying_for_tx, :contract_call_tx], account_pk, other_pk},
        # paying_for paid by the account around a call by someone else
        {6, [{:paying_for_tx, 1, account_pk}, {:paying_for_tx, inner_pos, other_pk}],
         [:contract_call_tx], account_pk, other_pk},
        # contract created by the account, which mints to it
        {7, [{:contract_create_tx, 1, account_pk}], [], contract_pk, account_pk},
        # ga_meta around paying_for paid by the account for a call by the account
        {8, [{:ga_meta_tx, inner_pos, account_pk}, {:paying_for_tx, inner_pos, account_pk}],
         [:paying_for_tx, :contract_call_tx], account_pk, other_pk}
      ]

      store =
        transfers
        |> Enum.reduce(empty_store(), fn {txi, fields, inner_types, from_pk, to_pk}, store ->
          store =
            Enum.reduce(fields, store, fn {tx_type, pos, pk}, store ->
              Store.put(store, Model.Field, Model.field(index: {tx_type, pos, pk, txi}))
            end)

          inner_types
          |> Enum.reduce(store, fn inner_type, store ->
            Store.put(store, Model.InnerType, Model.type(index: {inner_type, txi}))
          end)
          |> Store.put(
            Model.AexnTransfer,
            Model.aexn_transfer(
              index: {:aex9, from_pk, txi, 0, to_pk, txi * 10},
              contract_pk: contract_pk
            )
          )
          |> Store.put(
            Model.RevAexnTransfer,
            Model.rev_aexn_transfer(index: {:aex9, to_pk, txi, 0, from_pk, txi * 10})
          )
          |> Store.put(
            Model.Tx,
            Model.tx(index: txi, block_index: {height, mbi}, id: "tx-hash#{txi}")
          )
        end)
        |> Store.put(Model.Block, Model.block(index: {height, -1}, hash: TS.key_block_hash(0)))
        |> Store.put(Model.Block, Model.block(index: {height, mbi}, hash: TS.micro_block_hash(0)))
        |> Store.put(
          Model.AexnContract,
          Model.aexn_contract(index: {:aex9, contract_pk}, meta_info: {"AEXName", "AEX", 18})
        )

      amounts = fn activities ->
        Enum.map(activities, fn %{"type" => "Aex9TransferEvent", "payload" => payload} ->
          payload["amount"]
        end)
      end

      with_mocks [{Db, [:passthrough], [get_block_time: fn _block_hash -> 456 end]}] do
        assert %{"prev" => nil, "data" => page1, "next" => next_url} =
                 conn
                 |> with_store(store)
                 |> get("/v3/accounts/#{account}/activities",
                   owned_only: true,
                   type: "aex9",
                   direction: "forward",
                   limit: 3
                 )
                 |> json_response(200)

        assert [10, 20, 50] == amounts.(page1)

        assert %{"prev" => prev_url, "data" => page2, "next" => nil} =
                 conn
                 |> with_store(store)
                 |> get(next_url)
                 |> json_response(200)

        assert [70, 80] == amounts.(page2)

        assert %{"data" => ^page1} =
                 conn
                 |> with_store(store)
                 |> get(prev_url)
                 |> json_response(200)

        assert %{"prev" => nil, "data" => backward, "next" => nil} =
                 conn
                 |> with_store(store)
                 |> get("/v3/accounts/#{account}/activities", owned_only: true, type: "aex9")
                 |> json_response(200)

        assert [80, 70, 50, 20, 10] == amounts.(backward)
      end
    end

    test "when ownership_only param given, it returns the aexn transfers of the account within the scope",
         %{conn: conn} do
      account_pk = TS.address(0)
      other_pk = TS.address(1)
      contract_pk = TS.address(2)
      account = Enc.encode(:account_pubkey, account_pk)

      # a call by the account in each generation, with txi = height
      store =
        1..5
        |> Enum.reduce(empty_store(), fn txi, store ->
          store
          |> Store.put(
            Model.Block,
            Model.block(index: {txi, -1}, tx_index: txi, hash: <<txi::256>>)
          )
          |> Store.put(Model.Block, Model.block(index: {txi, 0}, hash: <<100 + txi::256>>))
          |> Store.put(Model.Tx, Model.tx(index: txi, block_index: {txi, 0}, id: "tx-hash#{txi}"))
          |> Store.put(Model.Field, Model.field(index: {:contract_call_tx, 1, account_pk, txi}))
          |> Store.put(
            Model.AexnTransfer,
            Model.aexn_transfer(
              index: {:aex9, account_pk, txi, 0, other_pk, txi * 10},
              contract_pk: contract_pk
            )
          )
        end)
        |> Store.put(
          Model.AexnContract,
          Model.aexn_contract(index: {:aex9, contract_pk}, meta_info: {"AEXName", "AEX", 18})
        )

      with_mocks [{Db, [:passthrough], [get_block_time: fn _block_hash -> 456 end]}] do
        for {scope, amounts} <- [{"gen:2-4", [20, 30, 40]}, {"gen:4-2", [40, 30, 20]}] do
          assert %{"data" => page1, "next" => next_url} =
                   conn
                   |> with_store(store)
                   |> get("/v3/accounts/#{account}/activities",
                     owned_only: true,
                     type: "aex9",
                     scope: scope,
                     limit: 2
                   )
                   |> json_response(200)

          assert %{"data" => page2, "next" => nil} =
                   conn
                   |> with_store(store)
                   |> get(next_url)
                   |> json_response(200)

          assert amounts == Enum.map(page1 ++ page2, & &1["payload"]["amount"])
        end
      end
    end

    test "when ownership_only param given, it doesn't read the txs of aexn transfers made by others",
         %{conn: conn} do
      account_pk = TS.address(0)
      other_pk = TS.address(1)
      contract_pk = TS.address(2)
      account = Enc.encode(:account_pubkey, account_pk)

      store =
        1..50
        |> Enum.reduce(empty_store(), fn txi, store ->
          store
          |> Store.put(
            Model.AexnTransfer,
            Model.aexn_transfer(
              index: {:aex9, account_pk, txi, 0, other_pk, txi},
              contract_pk: contract_pk
            )
          )
          |> Store.put(Model.Tx, Model.tx(index: txi, block_index: {1, 0}, id: "tx-hash#{txi}"))
        end)
        |> Store.put(Model.Field, Model.field(index: {:contract_call_tx, 1, account_pk, 51}))
        |> Store.put(Model.Tx, Model.tx(index: 51, block_index: {1, 0}, id: "tx-hash51"))

      with_mocks [{Db, [:passthrough], []}] do
        for direction <- ~w(forward backward) do
          assert %{"prev" => nil, "data" => [], "next" => nil} =
                   conn
                   |> with_store(store)
                   |> get("/v3/accounts/#{account}/activities",
                     owned_only: true,
                     type: "aexn",
                     direction: direction
                   )
                   |> json_response(200)
        end

        assert_not_called(Db.get_tx_data(:_))
      end
    end

    test "when ownership_only param given, it skips non-initiated activities", %{conn: conn} do
      account_pk = TS.address(0)
      account = Enc.encode(:account_pubkey, account_pk)
      next_account_pk = TS.address(1)
      paying_for_recipient_pos = Fields.field_pos_mask(:paying_for_tx, 2)
      ga_meta_recipient_pos = Fields.field_pos_mask(:ga_meta_tx, 2)
      height = 398
      mbi = 2
      kb_hash = TS.key_block_hash(0)
      mb_hash = TS.micro_block_hash(0)

      store =
        empty_store()
        |> Store.put(Model.Field, Model.field(index: {:spend_tx, 2, account_pk, 1}))
        |> Store.put(
          Model.Field,
          Model.field(index: {:contract_create_tx, nil, next_account_pk, 2})
        )
        |> Store.put(
          Model.Field,
          Model.field(index: {:channel_create_tx, 3, account_pk, 3})
        )
        |> Store.put(
          Model.Field,
          Model.field(index: {:name_preclaim_tx, 3, account_pk, 5})
        )
        |> Store.put(
          Model.Field,
          Model.field(index: {:name_transfer_tx, 4, account_pk, 6})
        )
        |> Store.put(
          Model.Field,
          Model.field(index: {:spend_tx, 2, account_pk, 7})
        )
        |> Store.put(
          Model.Field,
          Model.field(index: {:paying_for_tx, paying_for_recipient_pos, account_pk, 8})
        )
        |> Store.put(Model.InnerType, Model.type(index: {:spend_tx, 8}))
        |> Store.put(
          Model.Field,
          Model.field(index: {:ga_meta_tx, ga_meta_recipient_pos, account_pk, 9})
        )
        |> Store.put(Model.InnerType, Model.type(index: {:spend_tx, 9}))
        |> Store.put(Model.Block, Model.block(index: {height, -1}, hash: kb_hash))
        |> Store.put(Model.Block, Model.block(index: {height, mbi}, hash: mb_hash))

      assert %{"prev" => nil, "data" => [], "next" => _next_url} =
               conn
               |> with_store(store)
               |> get("/v3/accounts/#{account}/activities", owned_only: 1, direction: "forward")
               |> json_response(200)
    end

    test "it returns ga_meta and paying_for transactions where the account is in the inner transaction",
         %{conn: conn} do
      account_pk = TS.address(0)
      payer_pk = TS.address(1)
      ga_pk = TS.address(2)
      account = Enc.encode(:account_pubkey, account_pk)
      payer = Enc.encode(:account_pubkey, payer_pk)
      ga = Enc.encode(:account_pubkey, ga_pk)
      account_id = :aeser_id.create(:account, account_pk)
      payer_id = :aeser_id.create(:account, payer_pk)
      ga_id = :aeser_id.create(:account, ga_pk)
      inner_sender_pos = Fields.field_pos_mask(:paying_for_tx, 1)
      inner_recipient_pos = Fields.field_pos_mask(:ga_meta_tx, 2)
      height = 398
      mbi = 2
      kb_hash = TS.key_block_hash(0)
      mb_hash = TS.micro_block_hash(0)
      enc_mb_hash = Enc.encode(:micro_block_hash, mb_hash)

      {:ok, spend_from_account_aetx} =
        :aec_spend_tx.new(%{
          sender_id: account_id,
          recipient_id: ga_id,
          amount: 1,
          fee: 2,
          nonce: 3,
          payload: ""
        })

      {:ok, spend_to_account_aetx} =
        :aec_spend_tx.new(%{
          sender_id: ga_id,
          recipient_id: account_id,
          amount: 1,
          fee: 2,
          nonce: 3,
          payload: ""
        })

      {:ok, paying_for_aetx} =
        :aec_paying_for_tx.new(%{
          payer_id: payer_id,
          nonce: 1,
          fee: 100,
          tx: :aetx_sign.new(spend_from_account_aetx, [])
        })

      {:ok, ga_meta_aetx} =
        :aega_meta_tx.new(%{
          ga_id: ga_id,
          auth_data: <<1::256>>,
          abi_version: 1,
          gas: 20_000,
          gas_price: 1_000,
          fee: 100,
          tx: :aetx_sign.new(spend_to_account_aetx, [])
        })

      {:ok, self_paying_for_aetx} =
        :aec_paying_for_tx.new(%{
          payer_id: account_id,
          nonce: 1,
          fee: 100,
          tx: :aetx_sign.new(spend_from_account_aetx, [])
        })

      aetxs = %{
        "tx-hash1" => paying_for_aetx,
        "tx-hash2" => ga_meta_aetx,
        "tx-hash3" => self_paying_for_aetx
      }

      store =
        empty_store()
        |> Store.put(Model.Field, Model.field(index: {:paying_for_tx, 1, payer_pk, 1}))
        |> Store.put(
          Model.Field,
          Model.field(index: {:paying_for_tx, inner_sender_pos, account_pk, 1})
        )
        |> Store.put(Model.Tx, Model.tx(index: 1, block_index: {height, mbi}, id: "tx-hash1"))
        |> Store.put(Model.Type, Model.type(index: {:paying_for_tx, 1}))
        |> Store.put(Model.InnerType, Model.type(index: {:spend_tx, 1}))
        |> Store.put(Model.Field, Model.field(index: {:ga_meta_tx, 1, ga_pk, 2}))
        |> Store.put(
          Model.Field,
          Model.field(index: {:ga_meta_tx, inner_recipient_pos, account_pk, 2})
        )
        |> Store.put(Model.Tx, Model.tx(index: 2, block_index: {height, mbi}, id: "tx-hash2"))
        |> Store.put(Model.Type, Model.type(index: {:ga_meta_tx, 2}))
        |> Store.put(Model.InnerType, Model.type(index: {:spend_tx, 2}))
        |> Store.put(Model.Field, Model.field(index: {:paying_for_tx, 1, account_pk, 3}))
        |> Store.put(
          Model.Field,
          Model.field(index: {:paying_for_tx, inner_sender_pos, account_pk, 3})
        )
        |> Store.put(Model.Tx, Model.tx(index: 3, block_index: {height, mbi}, id: "tx-hash3"))
        |> Store.put(Model.Type, Model.type(index: {:paying_for_tx, 3}))
        |> Store.put(Model.InnerType, Model.type(index: {:spend_tx, 3}))
        |> Store.put(Model.Block, Model.block(index: {height, -1}, hash: kb_hash))
        |> Store.put(Model.Block, Model.block(index: {height, mbi}, hash: mb_hash))

      with_mocks [
        {Db, [:passthrough],
         [
           get_tx_data: fn tx_hash ->
             aetx = Map.fetch!(aetxs, tx_hash)
             {tx_type, tx_rec} = :aetx.specialize_type(aetx)

             {"", tx_type, :aetx_sign.new(aetx, []), tx_rec}
           end,
           get_block_time: fn _block_hash ->
             456
           end
         ]},
        {:aec_chain, [:passthrough],
         get_ga_call: fn ^ga_pk, _auth_id, _block_hash -> {:error, :not_found} end},
        {:aec_db, [], [get_header: fn _block_hash -> :header end]},
        {:aetx_sign, [:passthrough],
         [
           serialize_for_client: fn :header, signed_tx ->
             aetx = :aetx_sign.tx(signed_tx)
             {mod, tx_rec} = :aetx.specialize_callback(aetx)
             %{"tx" => mod.for_client(tx_rec)}
           end
         ]}
      ] do
        assert %{"prev" => nil, "data" => [tx1, tx2, tx3], "next" => _next_url} =
                 conn
                 |> with_store(store)
                 |> get("/v3/accounts/#{account}/activities", direction: "forward")
                 |> json_response(200)

        assert %{
                 "height" => ^height,
                 "block_hash" => ^enc_mb_hash,
                 "type" => "PayingForTxEvent",
                 "payload" => %{
                   "tx" => %{
                     "payer_id" => ^payer,
                     "tx" => %{"tx" => %{"sender_id" => ^account, "type" => "SpendTx"}}
                   }
                 }
               } = tx1

        assert %{
                 "height" => ^height,
                 "block_hash" => ^enc_mb_hash,
                 "type" => "GAMetaTxEvent",
                 "payload" => %{
                   "tx" => %{
                     "ga_id" => ^ga,
                     "tx" => %{"tx" => %{"recipient_id" => ^account, "type" => "SpendTx"}}
                   }
                 }
               } = tx2

        assert %{
                 "height" => ^height,
                 "block_hash" => ^enc_mb_hash,
                 "type" => "PayingForTxEvent",
                 "payload" => %{
                   "tx" => %{
                     "payer_id" => ^account,
                     "tx" => %{"tx" => %{"sender_id" => ^account, "type" => "SpendTx"}}
                   }
                 }
               } = tx3
      end
    end

    test "when ownership_only param given, it skips inner transaction fields not owned by the account",
         %{conn: conn} do
      account_pk = TS.address(0)
      payer_pk = TS.address(1)
      account = Enc.encode(:account_pubkey, account_pk)
      contract = Enc.encode(:contract_pubkey, account_pk)
      account_id = :aeser_id.create(:account, account_pk)
      payer_id = :aeser_id.create(:account, payer_pk)
      inner_sender_pos = Fields.field_pos_mask(:paying_for_tx, 1)
      inner_recipient_pos = Fields.field_pos_mask(:paying_for_tx, 2)

      inner_contract_pos =
        Fields.field_pos_mask(:paying_for_tx, Node.tx_ids(:contract_call_tx).contract_id)

      height = 398
      mbi = 2
      kb_hash = TS.key_block_hash(0)
      mb_hash = TS.micro_block_hash(0)

      {:ok, spend_from_account_aetx} =
        :aec_spend_tx.new(%{
          sender_id: account_id,
          recipient_id: payer_id,
          amount: 1,
          fee: 2,
          nonce: 3,
          payload: ""
        })

      {:ok, spend_to_account_aetx} =
        :aec_spend_tx.new(%{
          sender_id: payer_id,
          recipient_id: account_id,
          amount: 1,
          fee: 2,
          nonce: 3,
          payload: ""
        })

      {:ok, contract_call_aetx} =
        :aect_call_tx.new(%{
          caller_id: payer_id,
          nonce: 2,
          contract_id: :aeser_id.create(:contract, account_pk),
          abi_version: 2,
          fee: 1,
          amount: 1,
          gas: 1,
          gas_price: 1,
          call_data: ""
        })

      aetxs =
        [spend_from_account_aetx, spend_to_account_aetx, contract_call_aetx]
        |> Enum.with_index(1)
        |> Map.new(fn {inner_aetx, txi} ->
          {:ok, paying_for_aetx} =
            :aec_paying_for_tx.new(%{
              payer_id: payer_id,
              nonce: 1,
              fee: 100,
              tx: :aetx_sign.new(inner_aetx, [])
            })

          {"tx-hash#{txi}", paying_for_aetx}
        end)

      store =
        empty_store()
        # Owned: the account is the inner tx sender
        |> Store.put(
          Model.Field,
          Model.field(index: {:paying_for_tx, inner_sender_pos, account_pk, 1})
        )
        |> Store.put(Model.InnerType, Model.type(index: {:spend_tx, 1}))
        |> Store.put(Model.Tx, Model.tx(index: 1, block_index: {height, mbi}, id: "tx-hash1"))
        # Skipped: the account is the inner tx recipient
        |> Store.put(
          Model.Field,
          Model.field(index: {:paying_for_tx, inner_recipient_pos, account_pk, 2})
        )
        |> Store.put(Model.InnerType, Model.type(index: {:spend_tx, 2}))
        |> Store.put(Model.Tx, Model.tx(index: 2, block_index: {height, mbi}, id: "tx-hash2"))
        # Owned: same as for a non-wrapped contract call
        |> Store.put(
          Model.Field,
          Model.field(index: {:paying_for_tx, inner_contract_pos, account_pk, 3})
        )
        |> Store.put(Model.InnerType, Model.type(index: {:contract_call_tx, 3}))
        |> Store.put(Model.Tx, Model.tx(index: 3, block_index: {height, mbi}, id: "tx-hash3"))
        |> Store.put(Model.Block, Model.block(index: {height, -1}, hash: kb_hash))
        |> Store.put(Model.Block, Model.block(index: {height, mbi}, hash: mb_hash))

      with_mocks [
        {Db, [:passthrough],
         [
           get_tx_data: fn tx_hash ->
             aetx = Map.fetch!(aetxs, tx_hash)
             {tx_type, tx_rec} = :aetx.specialize_type(aetx)

             {"", tx_type, :aetx_sign.new(aetx, []), tx_rec}
           end,
           get_block_time: fn _block_hash ->
             456
           end
         ]},
        {DbContract, [],
         [
           call_info: fn _state, _contract_pk, _txi -> :not_found end,
           call_fun_arg_res: fn _state, ^account_pk, _txi ->
             %{
               function: "fun",
               arguments: [],
               result: :ok,
               return: :ok
             }
           end,
           get_aexn_type: fn _state, ^account_pk -> nil end
         ]},
        {Contract, [:passthrough],
         call_rec: fn _signed_tx, ^account_pk, _block_hash -> {:error, :nocallrec} end},
        {:aec_db, [], [get_header: fn _block_hash -> :header end]},
        {:aetx_sign, [:passthrough],
         [
           serialize_for_client: fn :header, signed_tx ->
             aetx = :aetx_sign.tx(signed_tx)
             {mod, tx_rec} = :aetx.specialize_callback(aetx)
             %{"tx" => mod.for_client(tx_rec)}
           end
         ]}
      ] do
        assert %{"prev" => nil, "data" => [tx1, tx3], "next" => _next_url} =
                 conn
                 |> with_store(store)
                 |> get("/v3/accounts/#{account}/activities", owned_only: 1, direction: "forward")
                 |> json_response(200)

        assert %{
                 "type" => "PayingForTxEvent",
                 "payload" => %{"tx" => %{"tx" => %{"tx" => %{"sender_id" => ^account}}}}
               } = tx1

        assert %{
                 "type" => "PayingForTxEvent",
                 "payload" => %{"tx" => %{"tx" => %{"tx" => %{"contract_id" => ^contract}}}}
               } = tx3
      end
    end

    test "it labels nested wrapper transactions with the outer transaction type", %{conn: conn} do
      account_pk = TS.address(0)
      payer_pk = TS.address(1)
      ga_pk = TS.address(2)
      account = Enc.encode(:account_pubkey, account_pk)
      payer = Enc.encode(:account_pubkey, payer_pk)
      ga = Enc.encode(:account_pubkey, ga_pk)
      account_id = :aeser_id.create(:account, account_pk)
      payer_id = :aeser_id.create(:account, payer_pk)
      ga_id = :aeser_id.create(:account, ga_pk)
      auth_data = "auth-data"
      auth_id = :aec_hash.hash(:pubkey, <<ga_pk::binary, auth_data::binary>>)
      height = 398
      mbi = 2
      kb_hash = TS.key_block_hash(0)
      mb_hash = TS.micro_block_hash(0)

      {:ok, spend_aetx} =
        :aec_spend_tx.new(%{
          sender_id: ga_id,
          recipient_id: account_id,
          amount: 1,
          fee: 2,
          nonce: 3,
          payload: ""
        })

      {:ok, ga_meta_aetx} =
        :aega_meta_tx.new(%{
          ga_id: ga_id,
          auth_data: auth_data,
          abi_version: 1,
          gas: 20_000,
          gas_price: 1_000,
          fee: 100,
          tx: :aetx_sign.new(spend_aetx, [])
        })

      {:ok, paying_for_aetx} =
        :aec_paying_for_tx.new(%{
          payer_id: payer_id,
          nonce: 1,
          fee: 100,
          tx: :aetx_sign.new(ga_meta_aetx, [])
        })

      {:paying_for_tx, paying_for_tx} = :aetx.specialize_type(paying_for_aetx)
      signed_paying_for_tx = :aetx_sign.new(paying_for_aetx, [])
      tx_hash = :aetx_sign.hash(signed_paying_for_tx)

      with_mocks [
        {Db, [:passthrough],
         [
           get_tx_data: fn ^tx_hash ->
             {"", :paying_for_tx, signed_paying_for_tx, paying_for_tx}
           end,
           get_block_time: fn _block_hash ->
             456
           end
         ]},
        {:aec_chain, [:passthrough],
         get_ga_call: fn ^ga_pk, ^auth_id, _block_hash ->
           {:ok, :aega_call.new(ga_id, auth_id, 1, 2, 3, :ok, "")}
         end},
        {:aec_db, [], [get_header: fn _block_hash -> :header end]},
        {:aetx_sign, [:passthrough],
         [
           serialize_for_client: fn :header, signed_tx ->
             aetx = :aetx_sign.tx(signed_tx)
             {mod, tx_rec} = :aetx.specialize_callback(aetx)
             %{"tx" => mod.for_client(tx_rec)}
           end
         ]}
      ] do
        # PayingFor(GAMeta(Spend)) as indexed by the sync
        store =
          empty_store()
          |> Store.put(Model.Block, Model.block(index: {height, -1}, hash: kb_hash))
          |> Store.put(Model.Block, Model.block(index: {height, mbi}, hash: mb_hash))
          |> change_store(
            Transaction.transaction_mutations(
              signed_paying_for_tx,
              1,
              {height, mbi},
              mb_hash,
              0,
              %{}
            )
          )

        for {id, direction} <- [{account, "forward"}, {ga, "forward"}, {ga, "backward"}] do
          assert %{"prev" => nil, "data" => [activity], "next" => _next_url} =
                   conn
                   |> with_store(store)
                   |> get("/v3/accounts/#{id}/activities", direction: direction)
                   |> json_response(200)

          assert %{
                   "type" => "PayingForTxEvent",
                   "payload" => %{
                     "tx" => %{
                       "type" => "PayingForTx",
                       "payer_id" => ^payer,
                       "tx" => %{
                         "tx" => %{
                           "ga_id" => ^ga,
                           "tx" => %{"tx" => %{"recipient_id" => ^account}}
                         }
                       }
                     }
                   }
                 } = activity
        end
      end
    end

    test "when filtering by activity type, it returns filtered results", %{conn: conn} do
      account_pk = TS.address(0)
      account = Enc.encode(:account_pubkey, account_pk)
      another_account_pk = TS.address(1)
      another_account = Enc.encode(:account_pubkey, another_account_pk)
      height1 = 398
      height2 = 399
      txi1 = 123
      txi2 = 456
      txi3 = 789
      tx1_hash = TS.tx_hash(0)
      tx2_hash = TS.tx_hash(1)
      tx3_hash = TS.tx_hash(2)
      tx1_encoded = Enc.encode(:tx_hash, tx1_hash)
      tx3_encoded = Enc.encode(:tx_hash, tx3_hash)
      kb_hash1 = TS.key_block_hash(0)
      kb_hash2 = TS.key_block_hash(1)
      mb_hash1 = TS.key_block_hash(0)
      enc_mb_hash1 = Enc.encode(:micro_block_hash, mb_hash1)
      mb_hash2 = TS.key_block_hash(1)
      enc_mb_hash2 = Enc.encode(:micro_block_hash, mb_hash2)
      contract_pk = <<100::256>>
      meta_info = {"AEXName", "AEXSymbol", 10}

      store =
        empty_store()
        |> Store.put(
          Model.AexnTransfer,
          Model.aexn_transfer(
            index: {:aex9, account_pk, txi1, 1, another_account_pk, 1},
            contract_pk: contract_pk
          )
        )
        |> Store.put(Model.Tx, Model.tx(index: txi1, block_index: {height1, 0}, id: tx1_hash))
        |> Store.put(
          Model.RevAexnTransfer,
          Model.aexn_transfer(index: {:aex141, account_pk, txi2, 2, another_account_pk, 2})
        )
        |> Store.put(
          Model.AexnTransfer,
          Model.aexn_transfer(
            index: {:aex141, another_account_pk, txi2, 2, account_pk, 2},
            contract_pk: contract_pk
          )
        )
        |> Store.put(Model.Tx, Model.tx(index: txi2, block_index: {height2, 0}, id: tx2_hash))
        |> Store.put(
          Model.RevAexnTransfer,
          Model.aexn_transfer(index: {:aex9, account_pk, txi3, 3, another_account_pk, 3})
        )
        |> Store.put(
          Model.AexnTransfer,
          Model.aexn_transfer(
            index: {:aex9, another_account_pk, txi3, 3, account_pk, 3},
            contract_pk: contract_pk
          )
        )
        |> Store.put(Model.Tx, Model.tx(index: txi3, block_index: {height2, 0}, id: tx3_hash))
        |> Store.put(Model.Block, Model.block(index: {height1, -1}, hash: kb_hash1))
        |> Store.put(Model.Block, Model.block(index: {height1, 0}, hash: mb_hash1))
        |> Store.put(Model.Block, Model.block(index: {height2, -1}, hash: kb_hash2))
        |> Store.put(Model.Block, Model.block(index: {height2, 0}, hash: mb_hash2))
        |> Store.put(
          Model.AexnContract,
          Model.aexn_contract(index: {:aex9, contract_pk}, meta_info: meta_info)
        )

      with_mocks [
        {Db, [:passthrough],
         [
           get_block_time: fn _block_hash ->
             456
           end
         ]},
        {Fields, [:passthrough], []}
      ] do
        assert %{"prev" => nil, "data" => [activity1, activity2]} =
                 conn
                 |> with_store(store)
                 |> get("/v3/accounts/#{account}/activities", direction: "forward", type: "aex9")
                 |> json_response(200)

        assert %{
                 "height" => ^height1,
                 "type" => "Aex9TransferEvent",
                 "block_hash" => ^enc_mb_hash1,
                 "payload" => %{
                   "amount" => 1,
                   "log_idx" => 1,
                   "sender_id" => ^account,
                   "recipient_id" => ^another_account,
                   "tx_hash" => ^tx1_encoded
                 }
               } = activity1

        assert %{
                 "height" => ^height2,
                 "type" => "Aex9TransferEvent",
                 "block_hash" => ^enc_mb_hash2,
                 "payload" => %{
                   "sender_id" => ^another_account,
                   "recipient_id" => ^account,
                   "amount" => 3,
                   "log_idx" => 3,
                   "tx_hash" => ^tx3_encoded,
                   "token_symbol" => "AEXSymbol",
                   "token_name" => "AEXName",
                   "decimals" => 10
                 }
               } = activity2

        assert_not_called(Fields.account_fields_stream(:_, :_, :_, :_, :_, :_))
      end
    end

    test "when passing name instead of an account_id, but the name claim was made from contract call",
         %{conn: conn} do
      name = "asd.chain"
      name_hash = :aens_hash.name_hash(name)
      encoded_name_hash = Enc.encode(:name, name_hash)
      account_id = :aeser_id.create(:account, TS.address(0))
      encoded_account_id = Enc.encode(:account_pubkey, TS.address(0))
      height = 398
      txi = 123
      tx_hash = TS.tx_hash(0)
      encoded_tx_hash = Enc.encode(:tx_hash, tx_hash)
      kb_hash = TS.key_block_hash(0)
      mb_hash = TS.micro_block_hash(0)

      {:ok, aetx} =
        :aens_claim_tx.new(%{
          account_id: account_id,
          nonce: 111,
          name: name,
          name_salt: 1_111,
          name_fee: 11_111,
          fee: 111_111,
          ttl: 11_111_111
        })

      {:name_claim_tx, tx} = :aetx.specialize_type(aetx)

      store =
        empty_store()
        |> Store.put(Model.PlainName, Model.plain_name(index: name_hash, value: name))
        |> Store.put(Model.ActiveName, Model.name(index: name, active: height))
        |> Store.put(
          Model.Tx,
          Model.tx(index: txi, block_index: {height, 0}, id: tx_hash, time: 0)
        )
        |> Store.put(Model.Block, Model.block(index: {height, 0}, hash: mb_hash))
        |> Store.put(Model.Block, Model.block(index: {height, -1}, hash: kb_hash))
        |> Store.put(Model.NameClaim, Model.name_claim(index: {name, height, {txi, -1}}))

      with_mocks [
        {DbUtil, [],
         [
           read_node_tx_details: fn
             _state, {^txi, _idx} ->
               {tx, :name_claim_tx, tx_hash, :contract_call_tx, <<0::256>>}
           end
         ]},
        {Db, [],
         [
           get_block_time: fn
             ^mb_hash -> 456
           end
         ]}
      ] do
        assert %{"prev" => nil, "data" => [activity], "next" => _next_url} =
                 conn
                 |> with_store(store)
                 |> get("/v3/accounts/#{encoded_name_hash}/activities")
                 |> json_response(200)

        encoded_mb = Enc.encode(:micro_block_hash, mb_hash)

        assert %{
                 "height" => ^height,
                 "type" => "NameClaimEvent",
                 "block_hash" => ^encoded_mb,
                 "block_time" => 456,
                 "payload" => %{
                   "source_tx_hash" => ^encoded_tx_hash,
                   "source_tx_type" => "NameClaimTx",
                   "micro_time" => 0,
                   "tx" => %{
                     "account_id" => ^encoded_account_id,
                     "fee" => 111_111,
                     "name" => ^name,
                     "name_fee" => 11_111,
                     "name_salt" => 1_111,
                     "nonce" => 111,
                     "ttl" => 11_111_111
                   }
                 }
               } = activity

        refute is_nil(activity)
      end
    end
  end

  describe "account_counters" do
    test "it counts what the account has", %{conn: conn} do
      account_pk = TS.address(0)
      account = Enc.encode(:account_pubkey, account_pk)
      other_pk = TS.address(1)

      blocks_store =
        Enum.reduce(0..10, empty_store(), fn height, store ->
          Store.put(
            store,
            Model.Block,
            Model.block(index: {height, -1}, tx_index: 0, hash: TS.key_block_hash(0))
          )
        end)

      store =
        blocks_store
        |> Store.put(Model.Tx, Model.tx(index: 0, block_index: {10, 0}, id: "hash0"))
        |> Store.put(Model.Tx, Model.tx(index: 1, block_index: {10, 0}, id: "hash1"))
        |> Store.put(Model.Field, Model.field(index: {:spend_tx, 1, account_pk, 0}))
        |> Store.put(Model.Field, Model.field(index: {:spend_tx, 2, account_pk, 1}))
        |> Store.put(Model.Field, Model.field(index: {:spend_tx, 2, other_pk, 0}))
        |> Store.put(
          Model.AccountNamesCount,
          Model.account_names_count(index: account_pk, count: 3)
        )
        |> Store.put(
          Model.ActivitiesCount,
          Model.activities_count(index: account_pk, count: 40, height: 9)
        )

      assert %{
               "transactions" => 0,
               "activities" => 42,
               "aex9_tokens" => 0,
               "aex141_tokens" => 0,
               "tokens" => 0,
               "active_names" => 3
             } ==
               conn
               |> with_store(store)
               |> get("/v3/accounts/#{account}/counters")
               |> json_response(200)
    end

    test "it returns an error for an invalid account", %{conn: conn} do
      assert %{"error" => _error} =
               conn
               |> with_store(empty_store())
               |> get("/v3/accounts/invalid/counters")
               |> json_response(400)
    end
  end
end
