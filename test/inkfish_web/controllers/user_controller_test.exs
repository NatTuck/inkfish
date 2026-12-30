defmodule InkfishWeb.UserControllerTest do
  use InkfishWeb.ConnCase
  import Inkfish.Factory

  alias Inkfish.Secrets

  setup do
    dir =
      Path.join(
        "/tmp/ex_unit",
        "secrets-userctrl-#{System.unique_integer([:positive])}"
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

  describe "edit user" do
    setup [:create_user]

    test "renders form for editing chosen user", %{conn: conn, user: user} do
      conn =
        conn
        |> login("alice@example.com")
        |> get(~p"/users/#{user}/edit")

      assert html_response(conn, 200) =~ "Edit User"
    end
  end

  describe "update user" do
    setup [:create_user]

    test "redirects when data is valid", %{conn: conn, user: user} do
      conn =
        conn
        |> login("alice@example.com")
        |> put(~p"/users/#{user}", user: %{nickname: "Rob"})

      assert redirected_to(conn) == ~p"/users/#{user}"

      conn = get(conn, ~p"/users/#{user}")
      assert html_response(conn, 200) =~ "Rob"
    end
  end

  describe "update password" do
    defp admin(password) do
      insert(:user,
        email: "admin@example.com",
        is_admin: true,
        password: password,
        password_confirmation: password,
        hashed_password: Argon2.hash_pwd_salt(password)
      )
    end

    test "an admin password change while unlocked rewraps the key", %{
      conn: conn
    } do
      _admin = admin("oldpassword1234")

      assert {:ok, :bootstrapped} =
               Secrets.on_admin_login(
                 Inkfish.Users.get_user_by_email!("admin@example.com"),
                 "oldpassword1234"
               )

      conn =
        conn
        |> login("admin@example.com")
        |> put(
          ~p"/users/#{Inkfish.Users.get_user_by_email!("admin@example.com")}",
          %{
            "action" => "update_password",
            "user" => %{
              "password" => "newpassword1234",
              "password_confirmation" => "newpassword1234"
            }
          }
        )

      assert redirected_to(conn) =~ ~p"/users/"
      assert Secrets.status() == :unlocked

      :ok = Secrets.Server.lock()

      assert {:ok, :unlocked} =
               Secrets.on_admin_login(
                 Inkfish.Users.get_user_by_email!("admin@example.com"),
                 "newpassword1234"
               )
    end

    test "an admin password change while locked with a wrap is refused", %{
      conn: conn
    } do
      _admin = admin("oldpassword1234")

      {:ok, :bootstrapped} =
        Secrets.on_admin_login(
          Inkfish.Users.get_user_by_email!("admin@example.com"),
          "oldpassword1234"
        )

      :ok = Secrets.Server.lock()
      admin = Inkfish.Users.get_user_by_email!("admin@example.com")

      conn =
        conn
        |> login("admin@example.com")
        |> put(~p"/users/#{admin}", %{
          "action" => "update_password",
          "user" => %{
            "password" => "newpassword1234",
            "password_confirmation" => "newpassword1234"
          }
        })

      assert redirected_to(conn) == ~p"/users/#{admin.id}/edit"

      assert Inkfish.Users.get_user_by_email_and_password(
               "admin@example.com",
               "oldpassword1234"
             )

      refute Inkfish.Users.get_user_by_email_and_password(
               "admin@example.com",
               "newpassword1234"
             )
    end

    test "a non-admin password change is unaffected", %{conn: conn} do
      user = insert(:user, email: "plain@example.com")

      conn =
        conn
        |> login("plain@example.com")
        |> put(~p"/users/#{user}", %{
          "action" => "update_password",
          "user" => %{
            "password" => "newpassword1234",
            "password_confirmation" => "newpassword1234"
          }
        })

      assert redirected_to(conn) == ~p"/users/#{user}"
      assert Secrets.locked?()
    end
  end

  defp create_user(_) do
    user = insert(:user)
    {:ok, user: user}
  end
end
