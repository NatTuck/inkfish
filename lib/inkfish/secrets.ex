defmodule Inkfish.Secrets do
  @moduledoc """
  The encrypted secret store context.

  Secrets live encrypted on disk under a random master key. For each admin user
  the master key is wrapped with a key derived from that user's password. The
  master key is only held in memory by `Inkfish.Secrets.Server`, and only after
  an admin has logged in with their password (or the store has been
  bootstrapped). Until then every secret read or write returns
  `{:error, :locked}`.
  """

  import Ecto.Query, warn: false

  alias Inkfish.Repo
  alias Inkfish.Secrets.{Crypto, SecretKeyWrap, Server, Store}
  alias Inkfish.Users.User

  @type secret_result ::
          {:ok, binary()}
          | {:error, :locked | :not_found | :invalid_store | term()}

  ## Status

  def status(), do: Server.status()
  def locked?(), do: Server.status() == :locked

  ## Secret access

  @doc """
  Decrypts and returns the named secret.
  """
  @spec get(String.t()) :: secret_result()
  def get(name) when is_binary(name), do: Server.get(name)

  @doc """
  Encrypts and stores the named secret. The value is never returned or
  rendered anywhere; it is write-only from the UI's point of view.
  """
  @spec put(String.t(), binary()) :: :ok | {:error, term()}
  def put(name, value) when is_binary(name) and is_binary(value) do
    Server.put(name, value)
  end

  @doc """
  Lists stored secret names and their last-updated timestamps. Works while
  locked.
  """
  def list(), do: Server.list()

  ## Admin login / password hooks

  @doc """
  Called after an admin user authenticates with a password.

  - If the store has no master key yet, creates one, wraps it for this admin
    and unlocks the server.
  - If the server is locked and this admin has a wrap, unwraps the master key
    with their password and unlocks.
  - If the server is unlocked and this admin has no wrap (or a stale one),
    wraps the in-memory master key for them.

  Returns `{:ok, status}` where status describes what happened, or
  `{:error, reason}` when a wrap exists but cannot be unwrapped (for example
  the wrong password). A failure never prevents the login itself.
  """
  def on_admin_login(%User{} = user, password)
      when is_binary(password) do
    if user.is_admin do
      do_on_admin_login(user, password)
    else
      {:ok, :not_admin}
    end
  end

  defp do_on_admin_login(user, password) do
    wrap = get_wrap(user.id)
    server_status = Server.status()

    cond do
      server_status == :locked and wrap == nil and not store_initialized?() ->
        bootstrap(user, password)

      server_status == :locked and wrap == nil ->
        # The store exists but this admin cannot open it. Leave it locked; an
        # admin who has a wrap (or the unlock form) can open it.
        {:ok, :locked_no_wrap}

      server_status == :locked and wrap != nil ->
        unlock_with_wrap(user, password, wrap)

      server_status == :unlocked ->
        ensure_wrap_for_unlocked(user, password, wrap)

      true ->
        {:ok, :unknown}
    end
  end

  defp bootstrap(user, password) do
    key = Crypto.random_key()
    salt = Crypto.random_salt()
    params = Crypto.argon2_params()
    kek = Crypto.derive_kek(password, salt, params)
    wrapped = Crypto.encrypt(kek, key, Crypto.wrap_aad(user.id))

    case Server.initialize(key) do
      :ok ->
        with {:ok, _wrap} <- insert_wrap(user.id, salt, wrapped, params) do
          {:ok, :bootstrapped}
        else
          {:error, reason} -> {:error, reason}
        end

      {:error, :exists} ->
        # Another admin bootstrapped the store between our check and now. Do
        # not clobber it; this admin has no wrap yet and can be wrapped once
        # someone unlocks the store.
        {:ok, :race_lost}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp unlock_with_wrap(user, password, wrap) do
    params = wrap_params(wrap)
    kek = Crypto.derive_kek(password, wrap.salt, params)

    case Crypto.decrypt(kek, wrap, Crypto.wrap_aad(user.id)) do
      {:ok, key} ->
        case Server.unlock(key) do
          :ok ->
            {:ok, :unlocked}

          {:error, :wrong_key} ->
            # The wrap decrypts but no longer matches the store (for example
            # the master key was rotated while this wrap was left behind).
            # Drop the stale wrap and leave the store locked; the admin will
            # be wrapped on a later login while the store is unlocked. Never
            # drop the last wrap, though: it may be the only copy of the key
            # (e.g. the store file was replaced) and deleting it would make
            # the secrets permanently unrecoverable.
            if last_wrap_for?(user.id) do
              {:error, :wrong_key}
            else
              _ = Repo.delete(wrap)
              {:ok, :stale_wrap}
            end

          {:error, reason} ->
            {:error, reason}
        end

      {:error, _reason} ->
        {:error, :unwrap_failed}
    end
  end

  defp ensure_wrap_for_unlocked(user, password, wrap) do
    case Server.peek_key() do
      key when is_binary(key) ->
        salt = if wrap, do: wrap.salt, else: Crypto.random_salt()
        params = Crypto.argon2_params()
        kek = Crypto.derive_kek(password, salt, params)
        wrapped = Crypto.encrypt(kek, key, Crypto.wrap_aad(user.id))

        result =
          if wrap do
            wrap
            |> SecretKeyWrap.changeset(%{
              salt: salt,
              nonce: wrapped.nonce,
              ciphertext: wrapped.ciphertext,
              tag: wrapped.tag,
              t_cost: params.t_cost,
              m_cost: params.m_cost,
              parallelism: params.parallelism
            })
            |> Repo.update()
          else
            insert_wrap(user.id, salt, wrapped, params)
          end

        case result do
          {:ok, _wrap} -> {:ok, :wrapped}
          {:error, reason} -> {:error, reason}
        end

      _other ->
        {:ok, :locked}
    end
  end

  @doc """
  Rewraps the in-memory master key for `user` after their password changed.
  Only possible while the store is unlocked.
  """
  def on_password_changed(%User{is_admin: true} = user, new_password)
      when is_binary(new_password) do
    case Server.peek_key() do
      key when is_binary(key) ->
        wrap = get_wrap(user.id)
        salt = Crypto.random_salt()
        params = Crypto.argon2_params()
        kek = Crypto.derive_kek(new_password, salt, params)
        wrapped = Crypto.encrypt(kek, key, Crypto.wrap_aad(user.id))

        result =
          if wrap do
            wrap
            |> SecretKeyWrap.changeset(%{
              salt: salt,
              nonce: wrapped.nonce,
              ciphertext: wrapped.ciphertext,
              tag: wrapped.tag,
              t_cost: params.t_cost,
              m_cost: params.m_cost,
              parallelism: params.parallelism
            })
            |> Repo.update()
          else
            insert_wrap(user.id, salt, wrapped, params)
          end

        case result do
          {:ok, _wrap} -> {:ok, :rewrapped}
          {:error, reason} -> {:error, reason}
        end

      _other ->
        # Store is locked. If this admin has no wrap there is nothing to
        # rewrap and nothing to warn about; if they do have one it is now
        # stale (encrypted under the old password).
        if get_wrap(user.id) == nil do
          {:ok, :no_wrap}
        else
          {:error, :locked}
        end
    end
  end

  def on_password_changed(%User{}, _new_password), do: {:ok, :not_admin}

  @doc """
  Removes `user`'s wrapped key, if any, e.g. when they are demoted from admin
  or deleted. Refuses if this would remove the last wrap (which would make the
  master key unrecoverable).
  """
  def remove_wrap(%User{} = user) do
    wrap = get_wrap(user.id)

    if wrap do
      other_count =
        Repo.one(
          from w in SecretKeyWrap,
            where: w.user_id != ^user.id,
            select: count(w.id)
        )

      if other_count == 0 do
        {:error, :last_wrap}
      else
        Repo.delete(wrap)
        :ok
      end
    else
      :ok
    end
  end

  ## Rotation

  @doc """
  Generates a new master key, re-encrypts every stored secret under it, and
  replaces the acting admin's wrap with one for the new key. All other wraps
  are deleted; other admins regain the ability to unlock by logging in with
  their password while the store is unlocked (which wraps the new key for
  them).

  Requires the store to be unlocked.
  """
  def rotate(%User{} = actor, password) when is_binary(password) do
    if locked?() do
      {:error, :locked}
    else
      old_key = Server.peek_key()
      new_key = Crypto.random_key()
      wrap = prepare_wrap(actor, new_key, password)

      # The store file and the wraps table cannot be updated atomically
      # together. Rotate the store first, then replace the wraps in a single
      # transaction. If the transaction fails, roll the store back to the old
      # key so the surviving wraps still match; if even that fails, say so
      # loudly because the store is then under a key no wrap can open.
      with :ok <- Server.rotate(new_key) do
        result =
          try do
            Repo.transaction(fn ->
              Repo.delete_all(SecretKeyWrap)

              case insert_prepared_wrap(wrap) do
                {:ok, new_wrap} -> new_wrap
                {:error, reason} -> Repo.rollback(reason)
              end
            end)
          rescue
            error -> {:error, {:exception, Exception.message(error)}}
          catch
            kind, reason -> {:error, {:caught, kind, reason}}
          end

        case result do
          {:ok, _wrap} ->
            {:ok, :rotated}

          {:error, reason} ->
            case Server.rotate(old_key) do
              :ok ->
                {:error, {:wrap_update_failed, reason}}

              {:error, rollback_reason} ->
                {:error,
                 {:wrap_update_failed_and_rollback_failed, reason,
                  rollback_reason}}
            end
        end
      end
    end
  end

  defp prepare_wrap(user, key, password) do
    salt = Crypto.random_salt()
    params = Crypto.argon2_params()
    kek = Crypto.derive_kek(password, salt, params)
    wrapped = Crypto.encrypt(kek, key, Crypto.wrap_aad(user.id))

    %{
      user_id: user.id,
      salt: salt,
      nonce: wrapped.nonce,
      ciphertext: wrapped.ciphertext,
      tag: wrapped.tag,
      t_cost: params.t_cost,
      m_cost: params.m_cost,
      parallelism: params.parallelism
    }
  end

  defp insert_prepared_wrap(attrs) do
    attrs.user_id
    |> SecretKeyWrap.owned_changeset(%{
      salt: attrs.salt,
      nonce: attrs.nonce,
      ciphertext: attrs.ciphertext,
      tag: attrs.tag,
      t_cost: attrs.t_cost,
      m_cost: attrs.m_cost,
      parallelism: attrs.parallelism
    })
    |> Repo.insert()
  end

  ## Wraps

  def get_wrap(user_id) do
    Repo.get_by(SecretKeyWrap, user_id: user_id)
  end

  def list_wraps() do
    Repo.all(from w in SecretKeyWrap, order_by: w.user_id)
  end

  defp insert_wrap(user_id, salt, wrapped, params) do
    user_id
    |> SecretKeyWrap.owned_changeset(%{
      salt: salt,
      nonce: wrapped.nonce,
      ciphertext: wrapped.ciphertext,
      tag: wrapped.tag,
      t_cost: params.t_cost,
      m_cost: params.m_cost,
      parallelism: params.parallelism
    })
    |> Repo.insert()
  end

  defp wrap_params(wrap) do
    %{
      t_cost: wrap.t_cost,
      m_cost: wrap.m_cost,
      parallelism: wrap.parallelism
    }
  end

  defp store_initialized?() do
    Store.exists?() or Repo.aggregate(SecretKeyWrap, :count, :id) > 0
  end

  @doc """
  True when `user_id` has a wrapped key and no other user has one. Removing
  that wrap would make the master key unrecoverable.
  """
  def last_wrap_for?(user_id) do
    has_wrap =
      Repo.exists?(from w in SecretKeyWrap, where: w.user_id == ^user_id)

    other_wrap =
      Repo.exists?(from w in SecretKeyWrap, where: w.user_id != ^user_id)

    has_wrap and not other_wrap
  end
end
