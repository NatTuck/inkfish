defmodule InkfishWeb.SessionControllerTest do
  use InkfishWeb.ConnCase
  import Inkfish.Factory

  alias Inkfish.Secrets

  setup do
    dir =
      Path.join(
        "/tmp/ex_unit",
        "secrets-session-#{System.unique_integer([:positive])}"
      )

    old_dir = Application.get_env(:inkfish, :secrets_dir)
    Application.put_env(:inkfish, :secrets_dir, dir)
    Secrets.reset_for_test()

    on_exit(fn ->
      Secrets.Server.lock()
      Application.put_env(:inkfish, :secrets_dir, old_dir)
      File.rm_rf!(dir)
    end)

    %{dir: dir}
  end

  defp admin_user(password \\ "adminpassword123") do
    insert(:user,
      email: "admin@example.com",
      is_admin: true,
      password: password,
      password_confirmation: password,
      hashed_password: Argon2.hash_pwd_salt(password)
    )
  end

  test "log in", %{conn: conn} do
    form_data = %{
      "email" => "alice@example.com",
      "password" => "alicealice"
    }

    conn = post(conn, ~p"/session", form_data)

    assert Phoenix.Flash.get(conn.assigns[:flash], :info) ==
             "Logged in as alice@example.com"

    assert redirected_to(conn, 302) == ~p"/dashboard"
  end

  test "log out", %{conn: conn} do
    conn =
      conn
      |> login("alice@example.com")
      |> delete(~p"/session")

    assert Phoenix.Flash.get(conn.assigns[:flash], :info) == "Logged out."
    assert get_session(conn, :user_id) == nil
  end

  test "admin login bootstraps the secret store", %{conn: conn} do
    _admin = admin_user()
    assert Secrets.locked?()

    conn =
      post(conn, ~p"/session", %{
        "email" => "admin@example.com",
        "password" => "adminpassword123"
      })

    assert redirected_to(conn, 302) == ~p"/dashboard"
    assert Secrets.status() == :unlocked
  end

  test "failed login does not unlock the secret store", %{conn: conn} do
    _admin = admin_user()

    conn =
      post(conn, ~p"/session", %{
        "email" => "admin@example.com",
        "password" => "wrong-password-123"
      })

    assert redirected_to(conn, 302) == ~p"/"
    assert Secrets.locked?()
  end
end
