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
end
