defmodule Inkfish.SecretsHelpers do
  @moduledoc """
  Test-only helpers for the encrypted secret store.

  `setup_dir/1` points the store at a per-test directory and forgets the
  in-memory key, the wraps table and the on-disk store file. It lives here
  rather than in `Inkfish.Secrets` so it is not compiled into the production
  release.
  """

  alias Inkfish.Repo
  alias Inkfish.Secrets.{SecretKeyWrap, Server, Store}

  defp reset_for_test() do
    Server.lock()
    Repo.delete_all(SecretKeyWrap)
    File.rm(Store.file_path())
    :ok
  end

  @doc """
  Points the secret store at a per-test directory and resets it. Returns the
  previous directory so the caller can restore it in `on_exit`.
  """
  def setup_dir(prefix) do
    dir =
      Path.join(
        "/tmp/ex_unit",
        "#{prefix}-#{System.unique_integer([:positive])}"
      )

    old_dir = Application.get_env(:inkfish, :secrets_dir)
    Application.put_env(:inkfish, :secrets_dir, dir)
    reset_for_test()
    {dir, old_dir}
  end

  def cleanup({dir, old_dir}) do
    Server.lock()
    Application.put_env(:inkfish, :secrets_dir, old_dir)
    File.rm_rf(dir)
  end
end
