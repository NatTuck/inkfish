defmodule Inkfish.Secrets.Crypto do
  @moduledoc """
  Low-level cryptography for the encrypted secret store.

  Secrets are encrypted with AES-256-GCM under a random master key. The master
  key is never stored in plaintext; for each admin user it is wrapped with a
  key derived from that user's password using Argon2id. The associated data
  binds each ciphertext to its purpose (secret name or user id), so a
  ciphertext cannot be swapped into another slot.
  """

  @key_bytes 32
  @nonce_bytes 12
  @tag_bytes 16
  @salt_bytes 16

  def key_bytes, do: @key_bytes

  def random_key(), do: :crypto.strong_rand_bytes(@key_bytes)

  def random_salt(), do: :crypto.strong_rand_bytes(@salt_bytes)

  def wrap_aad(user_id), do: "inkfish-secret-wrap-v1:#{user_id}"

  def secret_aad(name), do: "inkfish-secret-v1:#{name}"

  @doc """
  Encrypts `plaintext` under `key` with AES-256-GCM and the given associated
  data. Returns a map with the nonce, ciphertext and authentication tag.
  """
  def encrypt(key, plaintext, aad)
      when is_binary(key) and byte_size(key) == @key_bytes and
             is_binary(plaintext) and
             is_binary(aad) do
    nonce = :crypto.strong_rand_bytes(@nonce_bytes)

    {ciphertext, tag} =
      :crypto.crypto_one_time_aead(
        :aes_256_gcm,
        key,
        nonce,
        plaintext,
        aad,
        @tag_bytes,
        true
      )

    %{nonce: nonce, ciphertext: ciphertext, tag: tag}
  end

  @doc """
  Decrypts a map produced by `encrypt/3`.
  """
  def decrypt(
        key,
        %{nonce: nonce, ciphertext: ciphertext, tag: tag},
        aad
      )
      when is_binary(key) and byte_size(key) == @key_bytes and
             is_binary(nonce) and byte_size(nonce) == @nonce_bytes and
             is_binary(ciphertext) and is_binary(tag) and
             byte_size(tag) == @tag_bytes and is_binary(aad) do
    case :crypto.crypto_one_time_aead(
           :aes_256_gcm,
           key,
           nonce,
           ciphertext,
           aad,
           tag,
           false
         ) do
      plaintext when is_binary(plaintext) -> {:ok, plaintext}
      :error -> {:error, :decrypt_failed}
    end
  end

  def decrypt(_key, _encrypted, _aad), do: {:error, :decrypt_failed}

  @doc """
  The Argon2 parameters currently configured for password hashing. These are
  stored alongside each wrap so a wrap made under one configuration can still
  be unwrapped if the configuration changes.
  """
  def argon2_params() do
    %{
      t_cost: Application.get_env(:argon2_elixir, :t_cost, 3),
      m_cost: Application.get_env(:argon2_elixir, :m_cost, 16),
      parallelism: Application.get_env(:argon2_elixir, :parallelism, 4)
    }
  end

  @doc """
  Derives a 32-byte key-encryption key from a password and salt with Argon2id.
  """
  def derive_kek(password, salt, params)
      when is_binary(password) and is_binary(salt) and is_map(params) do
    raw =
      Argon2.Base.hash_password(password, salt,
        format: :raw_hash,
        hashlen: @key_bytes,
        t_cost: params.t_cost,
        m_cost: params.m_cost,
        parallelism: params.parallelism
      )

    Base.decode16!(raw, case: :mixed)
  end
end
