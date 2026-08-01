defmodule FreshTest do
  use ExUnit.Case

  alias Fresh.TestClient
  alias Fresh.TestServer

  setup_all do
    TestServer.start(8080)
    :ok
  end

  describe "Connecting to:" do
    setup do
      [welcome: "hello", pid: self(), opts: [error_logging: false, info_logging: false]]
    end

    test "Non-Existing Domain", state do
      TestClient.start(uri: "wss://none.bun.rip", state: state, opts: state[:opts])

      assert_receive {:error, {:connecting_failed, %Mint.TransportError{reason: :nxdomain}}}
    end

    test "Echo Server", state do
      TestClient.start_link(
        uri: "ws://localhost:8080/websocket",
        state: state,
        opts: state[:opts]
      )

      assert_receive {:data, {:text, "hello"}}
    end

    test "Echo Server with Registered Process", state do
      TestClient.start_link(
        uri: "ws://localhost:8080/websocket",
        state: state,
        opts: state[:opts] ++ [name: {:local, :client}]
      )

      assert_receive {:data, {:text, "hello"}}

      Fresh.send(:client, {:text, "hi :)"})
      assert_receive {:data, {:text, "hi :)"}}
    end

    test "resolves connection options again before reconnecting", state do
      test_pid = self()
      {:ok, token} = Agent.start_link(fn -> "first" end)

      connect_options = fn ->
        value = Agent.get(token, & &1)
        send(test_pid, {:connect_options, value})
        {:ok, headers: [{"authorization", "Bearer " <> value}]}
      end

      {:ok, client} =
        TestClient.start_link(
          uri: "ws://localhost:8080/websocket",
          state: state,
          opts: state[:opts] ++ [connect_options: connect_options]
        )

      assert_receive {:connect_options, "first"}
      assert_receive {:data, {:text, "hello"}}

      Agent.update(token, fn _ -> "second" end)
      Fresh.close(client, 1002, "")

      assert_receive {:close, 1000, ""}
      assert_receive {:connect_options, "second"}
      assert_receive {:data, {:text, "hello"}}
    end

    test "retries connection option callback failures", state do
      test_pid = self()
      {:ok, attempts} = Agent.start_link(fn -> 0 end)

      connect_options = fn ->
        attempt = Agent.get_and_update(attempts, &{&1, &1 + 1})
        send(test_pid, {:connect_options_attempt, attempt})

        case attempt do
          0 -> {:error, :token_unavailable}
          _ -> {:ok, headers: [{"authorization", "Bearer current"}]}
        end
      end

      {:ok, _client} =
        TestClient.start_link(
          uri: "ws://localhost:8080/websocket",
          state: Map.put(state, :reconnect_on_error, true),
          opts:
            state[:opts] ++
              [
                connect_options: connect_options,
                backoff_initial: 10,
                backoff_max: 10
              ]
        )

      assert_receive {:connect_options_attempt, 0}
      assert_receive {:error, {:connect_options_failed, :token_unavailable}}
      assert_receive {:connect_options_attempt, 1}
      assert_receive {:data, {:text, "hello"}}
    end

    test "retries when the connection option callback raises", state do
      test_pid = self()
      {:ok, attempts} = Agent.start_link(fn -> 0 end)

      connect_options = fn ->
        attempt = Agent.get_and_update(attempts, &{&1, &1 + 1})
        send(test_pid, {:connect_options_attempt, attempt})

        case attempt do
          0 -> raise "token read failed"
          _ -> {:ok, headers: [{"authorization", "Bearer current"}]}
        end
      end

      {:ok, client} =
        TestClient.start(
          uri: "ws://localhost:8080/websocket",
          state: Map.put(state, :reconnect_on_error, true),
          opts:
            state[:opts] ++
              [
                connect_options: connect_options,
                backoff_initial: 10,
                backoff_max: 10
              ]
        )

      on_exit(fn -> Process.exit(client, :kill) end)
      monitor = Process.monitor(client)

      assert_receive {:connect_options_attempt, 0}

      assert_receive {:error,
                      {:connect_options_failed,
                       {:connect_options_callback_failed, :error,
                        %RuntimeError{message: "token read failed"}}}}

      assert_receive {:connect_options_attempt, 1}
      assert_receive {:data, {:text, "hello"}}
      refute_receive {:DOWN, ^monitor, :process, ^client, _reason}
    end

    test "does not crash when a ping arrives before the upgrade response", state do
      {:ok, client} =
        TestClient.start(
          uri: "ws://localhost:8080/slow-forbidden",
          state: Map.put(state, :reconnect_on_error, true),
          opts:
            state[:opts] ++
              [
                ping_interval: 1,
                backoff_initial: 10,
                backoff_max: 10
              ]
        )

      on_exit(fn -> Process.exit(client, :kill) end)
      monitor = Process.monitor(client)

      assert_receive {:error, {:establishing_failed, _reason}}
      refute_receive {:DOWN, ^monitor, :process, ^client, _reason}
      assert Process.alive?(client)
    end

    test "does not crash when a frame is sent before the upgrade response", state do
      {:ok, client} =
        TestClient.start(
          uri: "ws://localhost:8080/slow-forbidden",
          state: Map.put(state, :reconnect_on_error, true),
          opts:
            state[:opts] ++
              [
                ping_interval: 0,
                backoff_initial: 10,
                backoff_max: 10
              ]
        )

      on_exit(fn -> Process.exit(client, :kill) end)
      monitor = Process.monitor(client)

      assert eventually_open?(client)
      Fresh.send(client, {:text, "not established yet"})

      assert_receive {:error, {:establishing_failed, _reason}}
      refute_receive {:DOWN, ^monitor, :process, ^client, _reason}
      assert Process.alive?(client)
    end
  end

  describe "Test Echo Server:" do
    setup do
      state = [
        welcome: "hi!",
        pid: self(),
        opts: [
          error_logging: false,
          info_logging: false,
          ping_interval: 5_000
        ]
      ]

      {:ok, pid} =
        TestClient.start(
          uri: "ws://localhost:8080/websocket",
          state: state,
          opts: state[:opts]
        )

      receive do
        {:data, {:text, "hi!"}} ->
          [pid: pid]
      end
    end

    test "Send Text Frame", %{pid: pid} do
      Fresh.send(pid, {:text, "how are you?"})
      assert_receive {:data, {:text, "how are you?"}}
    end

    test "Send Binary Frame", %{pid: pid} do
      Fresh.send(pid, {:binary, <<13, 37>>})
      assert_receive {:data, {:binary, <<13, 37>>}}
    end

    test "Send Ping Frame", %{pid: pid} do
      Fresh.send(pid, {:ping, "wow"})
      assert_receive {:control, {:ping, "wow"}}
    end

    test "Send Pong Frame", %{pid: pid} do
      Fresh.send(pid, {:pong, "lol"})
      assert_receive {:control, {:pong, "lol"}}
    end

    test "Send Multiple Frame", %{pid: pid} do
      Fresh.send(pid, {:text, "ur"})
      Fresh.send(pid, {:binary, "cool"})
      Fresh.send(pid, {:ping, ":)"})

      assert_receive {:data, {:text, "ur"}}
      assert_receive {:data, {:binary, "cool"}}
      assert_receive {:control, {:ping, ":)"}}
    end

    test "Send Message to Process", %{pid: pid} do
      send(pid, {:send_frame, {:binary, <<1, 2, 3>>}})
      assert_receive {:data, {:binary, <<1, 2, 3>>}}

      send(pid, :another)
      assert_receive {:info, :another}
    end

    test "Close Connection with Close Frame", %{pid: pid} do
      Fresh.send(pid, {:close, 1002, ""})
      assert_receive {:close, 1000, ""}
    end

    test "Close Connection from Callback", %{pid: pid} do
      assert Fresh.open?(pid) == true

      Fresh.send(pid, {:text, "try closing from callback"})

      assert_receive {:close, 1000, ""}
      assert Fresh.open?(pid) == false
    end

    test "Close Connection with Text Frame", %{pid: pid} do
      Fresh.send(pid, {:text, "close it!"})

      assert_receive {:close, 1013, "yessir"}
      assert_receive {:terminate, :shutdown}
    end

    test "Close Connection and Reconnect", %{pid: pid} do
      Fresh.close(pid, 1002, "")

      assert_receive {:close, 1000, ""}
      assert_receive {:data, {:text, "hi!"}}

      Fresh.send(pid, {:binary, "hello once again!"})
      assert_receive {:data, {:binary, "hello once again!"}}
    end

    test "Wait for Ping", _ do
      assert_receive {:control, {:ping, ""}}, 10_000
    end
  end

  defp eventually_open?(client, attempts \\ 100)

  defp eventually_open?(_client, 0), do: false

  defp eventually_open?(client, attempts) do
    if Fresh.open?(client) do
      true
    else
      Process.sleep(1)
      eventually_open?(client, attempts - 1)
    end
  catch
    :exit, _reason -> false
  end
end
