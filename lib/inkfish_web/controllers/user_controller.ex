defmodule InkfishWeb.UserController do
  use InkfishWeb, :controller

  alias Inkfish.Users
  alias Inkfish.Users.User

  plug :user_check_permission when action not in [:new, :create]

  def user_check_permission(conn, _foo) do
    id = conn.params["id"] || conn.assigns["current_user_id"]
    {id, _} = Integer.parse(id)
    user = conn.assigns[:current_user]

    if !user.is_admin && user.id != id do
      conn
      |> put_flash(:error, "Access denied.")
      |> redirect(to: ~p"/dashboard")
      |> halt
    else
      conn
    end
  end

  def new(conn, %{"token" => token}) do
    case Phoenix.Token.verify(conn, "reg_email", token, max_age: 86400) do
      {:ok, %{email: email}} ->
        changeset = Users.change_user(%User{email: email})
        render(conn, :new, changeset: changeset, token: token)

      :error ->
        conn
        |> put_flash(
          :error,
          "Bad token, probably expired. Request another link."
        )
        |> redirect(to: ~p"/")
    end
  end

  def create(conn, %{"user" => user_params, "token" => token}) do
    case Phoenix.Token.verify(conn, "reg_email", token, max_age: 86400) do
      {:ok, %{email: email}} ->
        user_params = Map.put(user_params, "email", User.normalize_email(email))

        case Users.create_user(user_params) do
          {:ok, user} ->
            conn
            |> put_session(:user_id, user.id)
            |> put_flash(:info, "Welcome, new user.")
            |> redirect(to: ~p"/dashboard")

          {:error, %Ecto.Changeset{} = changeset} ->
            conn
            |> put_flash(:error, "Error creating user, see details below.")
            |> render(:new, changeset: changeset, token: token)
        end

      :error ->
        conn
        |> put_flash(
          :error,
          "Bad token, probably expired. Request another link."
        )
        |> redirect(to: ~p"/")
    end
  end

  def show(conn, %{"id" => id}) do
    user = Users.get_user!(id)
    render(conn, :show, user: user)
  end

  def edit(conn, %{"id" => id}) do
    user = Users.get_user!(id)
    changeset = Users.change_user(user)

    conn
    |> assign(:password_changeset, Users.change_user_password(user))
    |> render(:edit, user: user, changeset: changeset)
  end

  def update(conn, %{"action" => "update_password", "user" => user_params}) do
    user = conn.assigns.current_user

    if user.is_admin and Inkfish.Secrets.locked?() and
         Inkfish.Secrets.get_wrap(user.id) != nil do
      conn
      |> put_flash(
        :error,
        "Secret storage is locked; unlock it on the Admin Secrets page before changing your password."
      )
      |> redirect(to: ~p"/users/#{user.id}/edit")
    else
      case Users.update_user_password(user, user_params) do
        {:ok, user} ->
          flash = password_change_secret_flash(user, user_params)

          conn
          |> put_flash(:info, "Password updated successfully.")
          |> maybe_put_secret_flash(flash)
          |> put_session(:user_return_to, ~p"/users/#{user.id}")
          |> redirect(to: ~p"/users/#{user}")

        {:error, pw_changeset} ->
          conn
          |> put_flash(:error, "Changing password failed")
          |> assign(:changeset, Users.change_user(user))
          |> assign(:password_changeset, pw_changeset)
          |> render(:edit, user: user)
      end
    end
  end

  def update(conn, %{"id" => id, "user" => user_params}) do
    user = Users.get_user!(id)

    case Users.update_user(user, user_params) do
      {:ok, user} ->
        conn
        |> put_flash(:info, "User updated successfully.")
        |> redirect(to: ~p"/users/#{user}")

      {:error, %Ecto.Changeset{} = changeset} ->
        conn
        |> assign(:password_changeset, Users.change_user_password(user))
        |> render(:edit, user: user, changeset: changeset)
    end
  end

  # Rewrap the admin's copy of the master key under the new password. If that
  # cannot happen the password has still changed, so tell the admin plainly
  # that their wrapped key is now stale and how to fix it.
  defp password_change_secret_flash(user, user_params) do
    if user.is_admin do
      case user_params["password"] do
        new_pass when is_binary(new_pass) and new_pass != "" ->
          case Inkfish.Secrets.on_password_changed(user, new_pass) do
            {:ok, _} ->
              nil

            {:error, reason} ->
              "Your password changed, but the secret storage key wrap could not be updated (" <>
                "#{inspect(reason)}). Log in again while the secret store is unlocked to refresh it."
          end

        _other ->
          nil
      end
    else
      nil
    end
  end

  defp maybe_put_secret_flash(conn, nil), do: conn

  defp maybe_put_secret_flash(conn, message) do
    put_flash(conn, :error, message)
  end
end
