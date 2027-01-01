defmodule Inkfish.Secrets.StoreTest do
  use ExUnit.Case, async: false

  alias Inkfish.Secrets.Store

  setup do
    dir =
      Path.join(
        "/tmp/ex_unit",
        "secrets-store-#{System.unique_integer([:positive])}"
      )

    File.rm_rf!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    %{dir: dir}
  end

  test "missing store loads as empty", %{dir: dir} do
    refute Store.exists?(dir)
    assert {:ok, %{key_check: nil, secrets: %{}}} = Store.load(dir)
  end

  test "save then load round trips and sets private permissions", %{dir: dir} do
    entry = %{
      nonce: <<1, 2, 3>>,
      ciphertext: "abc",
      tag: <<4, 5, 6>>,
      updated_at: "2026-01-01T00:00:00Z"
    }

    check = %{
      nonce: <<7, 8, 9>>,
      ciphertext: "check",
      tag: <<10, 11, 12>>,
      updated_at: nil
    }

    doc = %{key_check: check, secrets: %{"canvas_api_key" => entry}}

    assert :ok = Store.save(dir, doc)
    assert Store.exists?(dir)
    assert {:ok, loaded} = Store.load(dir)
    assert loaded.key_check.nonce == check.nonce
    assert loaded.key_check.ciphertext == check.ciphertext
    assert loaded.secrets["canvas_api_key"].nonce == entry.nonce
    assert loaded.secrets["canvas_api_key"].ciphertext == entry.ciphertext
    assert loaded.secrets["canvas_api_key"].tag == entry.tag
    assert loaded.secrets["canvas_api_key"].updated_at == entry.updated_at

    file_mode = File.stat!(Store.file_path(dir)).mode
    assert Bitwise.band(file_mode, 0o777) == 0o600

    dir_mode = File.stat!(dir).mode
    assert Bitwise.band(dir_mode, 0o777) == 0o700
  end

  test "save replaces the file atomically and leaves no temp files", %{dir: dir} do
    entry = %{nonce: "n", ciphertext: "c", tag: "t", updated_at: nil}
    assert :ok = Store.save(dir, %{key_check: nil, secrets: %{"a" => entry}})

    assert :ok =
             Store.save(dir, %{key_check: nil, secrets: %{"b" => entry}})

    assert {:ok, loaded} = Store.load(dir)
    assert Map.keys(loaded.secrets) == ["b"]

    files = File.ls!(dir)
    assert files == ["secrets.json"]
  end

  test "a corrupt store is an error, not an empty map", %{dir: dir} do
    File.mkdir_p!(dir)
    File.write!(Store.file_path(dir), "not json")

    assert {:error, :invalid_store} = Store.load(dir)
  end

  test "a store with a malformed entry is an error", %{dir: dir} do
    File.mkdir_p!(dir)

    File.write!(
      Store.file_path(dir),
      ~s({"version":1,"secrets":{"a":{"nonce":"!"}}})
    )

    assert {:error, :invalid_store} = Store.load(dir)
  end

  test "a malformed key check is an error", %{dir: dir} do
    File.mkdir_p!(dir)

    File.write!(
      Store.file_path(dir),
      ~s({"version":1,"key_check":{"nonce":"!"},"secrets":{}})
    )

    assert {:error, :invalid_store} = Store.load(dir)
  end
end
