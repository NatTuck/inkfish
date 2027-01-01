defmodule InkfishWeb.Admin.SecretController do
  use InkfishWeb, :controller

  alias Inkfish.Secrets
  alias Inkfish.Users.User

  plug InkfishWeb.Plugs.Breadcrumb, {"Admin Secrets", :admin_secret, :index}

  def index(conn, _params) do
    wraps = Secrets.list_wraps()
    wrapped_ids = MapSet.new(Enum.map(wraps, & &1.user_id))
    admin_users = Inkfish.Users.list_users() |> Enum.filter(& &1.is_admin)

    render(conn, "index.html",
      status: Secrets.status(),
      secrets: secrets_or_error(),
      admin_users: admin_users,
      wrapped_ids: wrapped_ids
    )
  end

  # Shown in the page rather than swallowed: a corrupt store must not look like
  # an empty one.
  defp secrets_or_error() do
    case Secrets.list() do
      {:ok, items} -> items
      {:error, reason} -> {:error, reason}
    end
  end

  def unlock(conn, %{"password" => password}) do
    user = conn.assigns[:current_user]

    if is_binary(password) and User.valid_password?(user, password) do
      case Secrets.on_admin_login(user, password) do
        {:ok, :unlocked} ->
          conn
          |> put_flash(:info, "Secret storage unlocked.")
          |> redirect(to: ~p"/admin/secrets")

        {:ok, :bootstrapped} ->
          conn
          |> put_flash(
            :info,
            "Secret storage initialized and unlocked for #{user.email}."
          )
          |> redirect(to: ~p"/admin/secrets")

        {:ok, :wrapped} ->
          conn
          |> put_flash(
            :info,
            "Secret storage unlocked; your key wrap was refreshed."
          )
          |> redirect(to: ~p"/admin/secrets")

        {:ok, :stale_wrap} ->
          conn
          |> put_flash(
            :error,
            "Secret storage is locked and your key wrap is stale (it no longer matches the store). Ask an admin whose wrap is current to unlock it; you'll be wrapped again on your next login."
          )
          |> redirect(to: ~p"/admin/secrets")

        {:ok, :race_lost} ->
          conn
          |> put_flash(
            :error,
            "Another admin initialized secret storage first. Ask them to unlock it, then log in again to be wrapped."
          )
          |> redirect(to: ~p"/admin/secrets")

        {:ok, :locked_no_wrap} ->
          conn
          |> put_flash(
            :error,
            "Secret storage is locked and you don't have a wrapped key. Ask an admin who has one to unlock it."
          )
          |> redirect(to: ~p"/admin/secrets")

        {:ok, :unknown} ->
          conn
          |> put_flash(:error, "Secret storage is in an unknown state.")
          |> redirect(to: ~p"/admin/secrets")

        {:error, :unwrap_failed} ->
          conn
          |> put_flash(
            :error,
            "Could not unlock secret storage with that password."
          )
          |> redirect(to: ~p"/admin/secrets")

        {:error, :wrong_key} ->
          conn
          |> put_flash(
            :error,
            "Your key wrap decrypts but does not match the current secret store (the store may have been restored from a backup or rotated elsewhere). The secrets cannot be unlocked until a wrap that matches the store is available."
          )
          |> redirect(to: ~p"/admin/secrets")

        {:error, reason} ->
          conn
          |> put_flash(
            :error,
            "Could not unlock secret storage: #{inspect(reason)}"
          )
          |> redirect(to: ~p"/admin/secrets")
      end
    else
      conn
      |> put_flash(:error, "Incorrect password.")
      |> redirect(to: ~p"/admin/secrets")
    end
  end

  def unlock(conn, _params) do
    conn
    |> put_flash(:error, "Password is required.")
    |> redirect(to: ~p"/admin/secrets")
  end

  def put_secret(conn, %{"secret" => %{"name" => name, "value" => value}}) do
    name = if is_binary(name), do: String.trim(name), else: ""
    value = if is_binary(value), do: value, else: ""

    cond do
      not Regex.match?(~r/^[a-z0-9_]+$/, name) ->
        conn
        |> put_flash(
          :error,
          "Secret name must be lowercase letters, digits and underscores."
        )
        |> redirect(to: ~p"/admin/secrets")

      value == "" ->
        conn
        |> put_flash(:error, "Secret value must not be empty.")
        |> redirect(to: ~p"/admin/secrets")

      true ->
        case Secrets.put(name, value) do
          :ok ->
            conn
            |> put_flash(:info, "Secret #{name} saved.")
            |> redirect(to: ~p"/admin/secrets")

          {:error, :locked} ->
            conn
            |> put_flash(:error, "Secret storage is locked; unlock it first.")
            |> redirect(to: ~p"/admin/secrets")

          {:error, reason} ->
            conn
            |> put_flash(:error, "Could not save secret: #{inspect(reason)}")
            |> redirect(to: ~p"/admin/secrets")
        end
    end
  end

  def put_secret(conn, _params) do
    conn
    |> put_flash(:error, "Secret name and value are required.")
    |> redirect(to: ~p"/admin/secrets")
  end

  def rotate(conn, %{"password" => password}) do
    user = conn.assigns[:current_user]

    if is_binary(password) and User.valid_password?(user, password) do
      case Secrets.rotate(user, password) do
        {:ok, :rotated} ->
          conn
          |> put_flash(
            :info,
            "Secret key rotated. Other admins must log in again to regain unlock ability."
          )
          |> redirect(to: ~p"/admin/secrets")

        {:error, :locked} ->
          conn
          |> put_flash(:error, "Secret storage is locked; unlock it first.")
          |> redirect(to: ~p"/admin/secrets")

        {:error, {:wrap_update_failed, reason}} ->
          conn
          |> put_flash(
            :error,
            "Could not rotate secret key: saving the new key wrap failed (#{inspect(reason)}). The store was rolled back to the previous key; nothing changed."
          )
          |> redirect(to: ~p"/admin/secrets")

        {:error, {:wrap_update_failed_and_rollback_failed, reason, rb_reason}} ->
          conn
          |> put_flash(
            :error,
            "Could not rotate secret key (#{inspect(reason)}) and rolling the store back to the previous key also failed (#{inspect(rb_reason)}). The secrets file is now encrypted under a key no admin wrap can open, so the store cannot be unlocked with any admin password. Restore the secrets file from a backup, or delete it and re-initialize the store (the existing secrets will be lost)."
          )
          |> redirect(to: ~p"/admin/secrets")

        {:error, reason} ->
          conn
          |> put_flash(
            :error,
            "Could not rotate secret key: #{inspect(reason)}"
          )
          |> redirect(to: ~p"/admin/secrets")
      end
    else
      conn
      |> put_flash(:error, "Incorrect password.")
      |> redirect(to: ~p"/admin/secrets")
    end
  end

  def rotate(conn, _params) do
    conn
    |> put_flash(:error, "Password is required.")
    |> redirect(to: ~p"/admin/secrets")
  end
end
