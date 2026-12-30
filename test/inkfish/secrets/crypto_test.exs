defmodule Inkfish.Secrets.CryptoTest do
  use ExUnit.Case, async: true

  alias Inkfish.Secrets.Crypto

  test "encrypt/decrypt round trip" do
    key = Crypto.random_key()

    encrypted =
      Crypto.encrypt(key, "s3cr3t", Crypto.secret_aad("canvas_api_key"))

    assert {:ok, "s3cr3t"} =
             Crypto.decrypt(key, encrypted, Crypto.secret_aad("canvas_api_key"))
  end

  test "decrypt fails with the wrong key" do
    key = Crypto.random_key()
    other = Crypto.random_key()

    encrypted =
      Crypto.encrypt(key, "s3cr3t", Crypto.secret_aad("canvas_api_key"))

    assert {:error, :decrypt_failed} =
             Crypto.decrypt(
               other,
               encrypted,
               Crypto.secret_aad("canvas_api_key")
             )
  end

  test "decrypt fails with the wrong associated data" do
    key = Crypto.random_key()

    encrypted =
      Crypto.encrypt(key, "s3cr3t", Crypto.secret_aad("canvas_api_key"))

    assert {:error, :decrypt_failed} =
             Crypto.decrypt(key, encrypted, Crypto.secret_aad("other_name"))
  end

  test "decrypt rejects malformed nonce or tag instead of raising" do
    key = Crypto.random_key()
    encrypted = Crypto.encrypt(key, "s3cr3t", Crypto.secret_aad("name"))

    assert {:error, :decrypt_failed} =
             Crypto.decrypt(
               key,
               %{encrypted | nonce: <<>>},
               Crypto.secret_aad("name")
             )

    assert {:error, :decrypt_failed} =
             Crypto.decrypt(
               key,
               %{encrypted | tag: <<>>},
               Crypto.secret_aad("name")
             )

    assert {:error, :decrypt_failed} =
             Crypto.decrypt(
               key,
               %{encrypted | nonce: <<1>>},
               Crypto.secret_aad("name")
             )
  end

  test "derive_kek is deterministic for a salt and params" do
    salt = Crypto.random_salt()
    params = Crypto.argon2_params()

    k1 = Crypto.derive_kek("hunter2hunter2", salt, params)
    k2 = Crypto.derive_kek("hunter2hunter2", salt, params)

    assert byte_size(k1) == 32
    assert k1 == k2
  end

  test "derive_kek changes with password and salt" do
    params = Crypto.argon2_params()
    salt = Crypto.random_salt()

    k1 = Crypto.derive_kek("password-one-1", salt, params)
    k2 = Crypto.derive_kek("password-two-2", salt, params)
    k3 = Crypto.derive_kek("password-one-1", Crypto.random_salt(), params)

    assert k1 != k2
    assert k1 != k3
  end
end
