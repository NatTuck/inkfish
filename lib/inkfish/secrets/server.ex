defmodule Inkfish.Secrets.Server do
  @moduledoc """
  Holds the secret master key in memory and reads/writes the encrypted secrets
  file.

  The key only exists in this process's state: it is nil until an admin logs in
  with a password that unwraps it (or the store is bootstrapped). When the key
  is nil every operation that needs to decrypt or encrypt a secret returns
  `{:error, :locked}`. The key is never written anywhere in plaintext and is
  not logged.
  """

  use GenServer

  alias Inkfish.LocalTime
  alias Inkfish.Secrets.{Crypto, Store}

  @key_check_aad "inkfish-key-check-v1"
  @key_check_value "inkfish-key-check"
  @default_timeout 5_000

  def start_link(_) do
    GenServer.start_link(__MODULE__, %{key: nil}, name: __MODULE__)
  end

  @doc "Whether the master key is currently in memory."
  def status() do
    call(:status, :locked)
  end

  @doc "Drops the master key from memory."
  def lock() do
    call(:lock, :ok)
  end

  @doc """
  Installs an already-unwrapped master key, verifying it against the store's
  key check when one is present. Returns `:ok`, `{:error, :wrong_key}` or an
  error from reading the store.
  """
  def unlock(key) do
    call({:unlock, key}, {:error, :unavailable})
  end

  @doc """
  Returns the in-memory master key, or nil. Only for the `Inkfish.Secrets`
  facade to wrap the key for admin users.
  """
  def peek_key() do
    call(:peek_key, nil)
  end

  @doc """
  Decrypts the named secret. Returns `{:ok, value}`, `{:error, :locked}`,
  `{:error, :not_found}`, or `{:error, reason}` if the store cannot be read.
  """
  def get(name) do
    call({:get, name}, {:error, :unavailable})
  end

  @doc """
  Encrypts and stores a secret. Returns `:ok`, `{:error, :locked}`, or
  `{:error, reason}`.
  """
  def put(name, value) do
    call({:put, name, value}, {:error, :unavailable})
  end

  @doc """
  Lists stored secret metadata (name and last-updated time, never values).
  Works while locked because names and timestamps are not secrets.
  """
  def list() do
    call(:list, {:error, :unavailable})
  end

  @doc """
  Creates the store document for a new master key, writes it to disk and
  adopts the key. Used for the initial bootstrap.
  """
  def initialize(key) do
    call({:initialize, key}, {:error, :unavailable})
  end

  @doc """
  Re-encrypts every stored secret under a new master key, writes the store
  atomically and adopts the new key. Requires the store to be unlocked so the
  existing secrets can be decrypted first.
  """
  def rotate(new_key) do
    call({:rotate, new_key}, {:error, :unavailable})
  end

  # Every public call goes through here. When the GenServer is down, crashes,
  # or times out, `GenServer.call/3` exits with the *request* in the exit
  # reason -- and the request can carry the master key or a secret value.
  # Callers like Bandit log 5xx exits via `Exception.format/3`, which would
  # print that tuple, and `format_status/1` cannot see the caller's exit.
  # Swallowing the exit and returning a plain error tuple keeps the secret out
  # of logs, crash reports and dev error pages.
  defp call(message, on_exit) do
    GenServer.call(__MODULE__, message, timeout())
  catch
    :exit, _reason -> on_exit
  end

  defp timeout() do
    Application.get_env(:inkfish, :secrets_call_timeout) || @default_timeout
  end

  ## GenServer callbacks

  @impl true
  def init(_) do
    {:ok, %{key: nil}}
  end

  @impl true
  def handle_call(:status, _from, state) do
    status = if is_binary(state.key), do: :unlocked, else: :locked
    {:reply, status, state}
  end

  def handle_call(:lock, _from, state) do
    {:reply, :ok, %{state | key: nil}}
  end

  def handle_call(:peek_key, _from, state) do
    {:reply, state.key, state}
  end

  def handle_call({:unlock, key}, _from, state) do
    if is_binary(key) and byte_size(key) == Crypto.key_bytes() do
      case verify_key(key) do
        :ok -> {:reply, :ok, %{state | key: key}}
        {:error, reason} -> {:reply, {:error, reason}, state}
      end
    else
      {:reply, {:error, :bad_key}, state}
    end
  end

  def handle_call({:get, _name}, _from, %{key: nil} = state) do
    {:reply, {:error, :locked}, state}
  end

  def handle_call({:get, name}, _from, state) do
    reply =
      with {:ok, doc} <- Store.load(),
           {:ok, entry} <- fetch_secret(doc.secrets, name),
           {:ok, value} <-
             Crypto.decrypt(state.key, entry, Crypto.secret_aad(name)) do
        {:ok, value}
      end

    {:reply, reply, state}
  end

  def handle_call({:put, _name, _value}, _from, %{key: nil} = state) do
    {:reply, {:error, :locked}, state}
  end

  def handle_call({:put, name, value}, _from, state) when is_binary(value) do
    reply =
      with {:ok, doc} <- Store.load(),
           encrypted <-
             Crypto.encrypt(state.key, value, Crypto.secret_aad(name)),
           entry <-
             Map.merge(encrypted, %{
               updated_at: DateTime.to_iso8601(LocalTime.now_utc())
             }),
           :ok <-
             Store.save(Store.dir(), %{
               doc
               | key_check: doc.key_check || key_check(state.key),
                 secrets: Map.put(doc.secrets, name, entry)
             }) do
        :ok
      end

    {:reply, reply, state}
  end

  def handle_call({:put, _name, _value}, _from, state) do
    {:reply, {:error, :invalid_value}, state}
  end

  def handle_call(:list, _from, state) do
    reply =
      with {:ok, doc} <- Store.load() do
        items =
          doc.secrets
          |> Enum.map(fn {name, entry} ->
            %{name: name, updated_at: entry.updated_at}
          end)
          |> Enum.sort_by(& &1.name)

        {:ok, items}
      end

    {:reply, reply, state}
  end

  def handle_call({:initialize, key}, _from, state) do
    if is_binary(key) and byte_size(key) == Crypto.key_bytes() do
      if Store.exists?() do
        # Never clobber an existing store; a concurrent bootstrap race must not
        # wipe secrets that were already written under the first key.
        {:reply, {:error, :exists}, state}
      else
        doc = %{key_check: key_check(key), secrets: %{}}

        case Store.save(Store.dir(), doc) do
          :ok -> {:reply, :ok, %{state | key: key}}
          {:error, reason} -> {:reply, {:error, reason}, state}
        end
      end
    else
      {:reply, {:error, :bad_key}, state}
    end
  end

  def handle_call({:rotate, _new_key}, _from, %{key: nil} = state) do
    {:reply, {:error, :locked}, state}
  end

  def handle_call({:rotate, new_key}, _from, state) do
    if is_binary(new_key) and byte_size(new_key) == Crypto.key_bytes() do
      reply =
        with {:ok, doc} <- Store.load(),
             {:ok, secrets} <- reencrypt_all(doc.secrets, state.key, new_key),
             :ok <-
               Store.save(Store.dir(), %{
                 key_check: key_check(new_key),
                 secrets: secrets
               }) do
          :ok
        end

      case reply do
        :ok -> {:reply, :ok, %{state | key: new_key}}
        error -> {:reply, error, state}
      end
    else
      {:reply, {:error, :bad_key}, state}
    end
  end

  defp fetch_secret(secrets, name) do
    case Map.fetch(secrets, name) do
      {:ok, entry} -> {:ok, entry}
      :error -> {:error, :not_found}
    end
  end

  defp reencrypt_all(secrets, old_key, new_key) do
    Enum.reduce_while(secrets, {:ok, %{}}, fn {name, entry}, {:ok, acc} ->
      case Crypto.decrypt(old_key, entry, Crypto.secret_aad(name)) do
        {:ok, plaintext} ->
          encrypted =
            Crypto.encrypt(new_key, plaintext, Crypto.secret_aad(name))

          entry =
            Map.merge(encrypted, %{updated_at: entry.updated_at})

          {:cont, {:ok, Map.put(acc, name, entry)}}

        {:error, reason} ->
          {:halt, {:error, {:rotate_decrypt_failed, name, reason}}}
      end
    end)
  end

  defp key_check(key) do
    Crypto.encrypt(key, @key_check_value, @key_check_aad)
  end

  defp verify_key(key) do
    with {:ok, doc} <- Store.load() do
      case doc.key_check do
        nil ->
          :ok

        check ->
          case Crypto.decrypt(key, check, @key_check_aad) do
            {:ok, @key_check_value} -> :ok
            _other -> {:error, :wrong_key}
          end
      end
    end
  end

  @impl true
  def format_status(status) do
    # Never let a crash report or :sys.get_status print the master key or a
    # secret value. The mailbox message carries them for unlock/initialize/
    # rotate/put, so redact by tag rather than by exact tuple shape. The log
    # (only populated under :sys.trace) also holds raw events, so drop it.
    Map.new(status, fn
      {:state, %{key: key} = state} -> {:state, %{state | key: redact(key)}}
      {:message, message} -> {:message, redact_message(message)}
      {:log, _log} -> {:log, :redacted}
      other -> other
    end)
  end

  defp redact_message(message)
       when is_tuple(message) and tuple_size(message) > 0 do
    elem(message, 0)
  end

  defp redact_message(_message), do: :redacted

  defp redact(nil), do: nil
  defp redact(_key), do: "[REDACTED]"
end
