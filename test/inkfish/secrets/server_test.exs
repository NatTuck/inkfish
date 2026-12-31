defmodule Inkfish.Secrets.ServerTest do
  use ExUnit.Case, async: false

  alias Inkfish.Secrets.{Crypto, Server, Store}

  setup do
    dir =
      Path.join(
        "/tmp/ex_unit",
        "secrets-server-#{System.unique_integer([:positive])}"
      )

    old_dir = Application.get_env(:inkfish, :secrets_dir)
    Application.put_env(:inkfish, :secrets_dir, dir)
    :ok = Server.lock()
    File.rm_rf!(dir)

    on_exit(fn ->
      :ok = Server.lock()
      Application.put_env(:inkfish, :secrets_dir, old_dir)
      File.rm_rf!(dir)
    end)

    %{dir: dir}
  end

  test "is locked until unlocked" do
    assert Server.status() == :locked
    assert {:error, :locked} = Server.get("canvas_api_key")
    assert {:error, :locked} = Server.put("canvas_api_key", "v")
    assert {:error, :locked} = Server.rotate(Crypto.random_key())
  end

  test "initialize writes a key check and unlocks" do
    key = Crypto.random_key()
    assert :ok = Server.initialize(key)
    assert Server.status() == :unlocked
    assert {:ok, doc} = Store.load()
    assert doc.key_check != nil
  end

  test "initialize refuses to overwrite an existing store" do
    key = Crypto.random_key()
    :ok = Server.initialize(key)
    :ok = Server.put("canvas_api_key", "keep-me")
    :ok = Server.lock()

    other_key = Crypto.random_key()
    assert {:error, :exists} = Server.initialize(other_key)
    assert Server.status() == :locked

    assert :ok = Server.unlock(key)
    assert {:ok, "keep-me"} = Server.get("canvas_api_key")
  end

  test "put repairs a missing key check" do
    key = Crypto.random_key()
    :ok = Server.initialize(key)

    # Simulate a store whose key check was lost: it is the state an
    # unlock-with-no-store-file leaves behind.
    File.write!(
      Store.file_path(),
      ~s({"version":1,"key_check":null,"secrets":{}})
    )

    :ok = Server.put("canvas_api_key", "value")

    assert {:ok, doc} = Store.load()
    assert doc.key_check != nil

    :ok = Server.lock()
    assert {:error, :wrong_key} = Server.unlock(Crypto.random_key())
    assert :ok = Server.unlock(key)
  end

  test "format_status redacts the key" do
    key = Crypto.random_key()
    :ok = Server.initialize(key)

    status = Server.format_status(%{state: %{key: key}, message: nil})
    assert status.state.key == "[REDACTED]"
    refute inspect(status) =~ Base.encode64(key)
  end

  test "format_status redacts key material from every mailbox message shape" do
    key = Crypto.random_key()

    for message <- [
          {:unlock, key},
          {:initialize, key},
          {:rotate, key},
          {:put, "canvas_api_key", "secret-value"},
          {:get, "canvas_api_key"}
        ] do
      status = Server.format_status(%{state: %{key: key}, message: message})

      assert status.state.key == "[REDACTED]"
      refute inspect(status) =~ "secret-value"
      refute inspect(status) =~ inspect(key)
    end
  end

  test "unlock accepts the matching key and rejects another" do
    key = Crypto.random_key()
    :ok = Server.initialize(key)
    :ok = Server.lock()

    assert {:error, :wrong_key} = Server.unlock(Crypto.random_key())
    assert Server.status() == :locked

    assert :ok = Server.unlock(key)
    assert Server.status() == :unlocked
  end

  test "put and get round trip, and the value is not on disk" do
    key = Crypto.random_key()
    :ok = Server.initialize(key)
    :ok = Server.put("canvas_api_key", "plaintext-value")

    assert {:ok, "plaintext-value"} = Server.get("canvas_api_key")
    assert {:ok, [%{name: "canvas_api_key"}]} = Server.list()
    refute File.read!(Store.file_path()) =~ "plaintext-value"
  end

  test "get returns not_found for an unknown name" do
    :ok = Server.initialize(Crypto.random_key())
    assert {:error, :not_found} = Server.get("nope")
  end

  test "rotate re-encrypts under a new key and invalidates the old one" do
    old_key = Crypto.random_key()
    new_key = Crypto.random_key()
    :ok = Server.initialize(old_key)
    :ok = Server.put("canvas_api_key", "secret-value")

    assert :ok = Server.rotate(new_key)
    assert {:ok, "secret-value"} = Server.get("canvas_api_key")

    :ok = Server.lock()
    assert {:error, :wrong_key} = Server.unlock(old_key)
    assert :ok = Server.unlock(new_key)
    assert {:ok, "secret-value"} = Server.get("canvas_api_key")
  end

  test "a timed-out or dead server does not leak the request in an exit" do
    key = Crypto.random_key()
    :ok = Server.initialize(key)

    old_timeout = Application.get_env(:inkfish, :secrets_call_timeout)
    Application.put_env(:inkfish, :secrets_call_timeout, 10)
    # Suspending the server makes every call below time out. The messages are
    # queued in the server's mailbox, so the `{:put, ...}` below actually
    # executes when `:sys.resume/1` runs in the `after` block -- it re-saves
    # the secret under the still-current key. That is harmless here because
    # setup's `on_exit` locks the server and removes the temp dir afterwards,
    # so the test does not depend on the put being skipped.
    :sys.suspend(Server)

    try do
      assert {:error, :unavailable} =
               Server.put("canvas_api_key", "SUPER-SECRET-VALUE")

      assert {:error, :unavailable} = Server.unlock(key)
      assert {:error, :unavailable} = Server.rotate(Crypto.random_key())
      assert {:error, :unavailable} = Server.get("canvas_api_key")
    after
      :sys.resume(Server)

      if old_timeout do
        Application.put_env(:inkfish, :secrets_call_timeout, old_timeout)
      else
        Application.delete_env(:inkfish, :secrets_call_timeout)
      end
    end
  end
end
