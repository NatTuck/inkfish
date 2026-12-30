defmodule Inkfish.Secrets.Store do
  @moduledoc """
  Reads and writes the encrypted secrets file.

  The file lives in `config :inkfish, :secrets_dir` (default
  `~/.config/inkfish/secrets`) and contains only ciphertexts and their nonces,
  tags and update timestamps, plus an encrypted key-check value used to detect
  a stale wrap. Writes are atomic (temp file in the same directory followed by
  a rename) and the directory and file are restricted to the owning user
  (0700 / 0600).
  """

  @file_name "secrets.json"

  def dir() do
    Application.get_env(:inkfish, :secrets_dir, "~/.config/inkfish/secrets")
    |> Path.expand()
  end

  def file_path(dir \\ dir()), do: Path.join(dir, @file_name)

  def exists?(dir \\ dir()), do: File.exists?(file_path(dir))

  @doc """
  Loads the store document from disk. A missing file is an empty document, not
  an error. Returns `{:ok, %{key_check: map | nil, secrets: map}}` or
  `{:error, reason}`.
  """
  def load(dir \\ dir()) do
    case File.read(file_path(dir)) do
      {:error, :enoent} ->
        {:ok, %{key_check: nil, secrets: %{}}}

      {:error, reason} ->
        {:error, reason}

      {:ok, body} ->
        with {:ok, data} <- Jason.decode(body),
             {:ok, doc} <- decode_doc(data) do
          {:ok, doc}
        else
          _other -> {:error, :invalid_store}
        end
    end
  end

  @doc """
  Atomically writes a store document to disk.
  """
  def save(dir, %{secrets: secrets} = doc) when is_map(secrets) do
    path = file_path(dir)
    tmp = Path.join(dir, ".#{@file_name}.#{random_suffix()}.tmp")

    body =
      Jason.encode!(%{
        "version" => 1,
        "key_check" => encode_entry(Map.get(doc, :key_check)),
        "secrets" => encode_secrets(secrets)
      })

    with :ok <- File.mkdir_p(dir),
         :ok <- File.chmod(dir, 0o700),
         :ok <- write_private(tmp, body),
         :ok <- File.rename(tmp, path) do
      :ok
    else
      {:error, reason} = error ->
        File.rm(tmp)
        _ = reason
        error
    end
  end

  defp random_suffix() do
    :crypto.strong_rand_bytes(6) |> Base.encode16(case: :lower)
  end

  defp write_private(path, body) do
    # The directory is already 0700, so nobody else can traverse into it while
    # the freshly created temp file is briefly at the default umask. Restrict
    # the file itself to 0600 before anything is written to it.
    case :file.open(path, [:write, :binary, :exclusive]) do
      {:ok, fd} ->
        result =
          with :ok <- :file.change_mode(path, 0o600),
               :ok <- :file.write(fd, body) do
            :file.sync(fd)
          end

        close_result = :file.close(fd)

        case result do
          :ok -> close_result
          error -> error
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp encode_entry(nil), do: nil

  defp encode_entry(entry) do
    %{
      "nonce" => Base.encode64(entry.nonce),
      "ciphertext" => Base.encode64(entry.ciphertext),
      "tag" => Base.encode64(entry.tag),
      "updated_at" => Map.get(entry, :updated_at)
    }
  end

  defp encode_secrets(secrets) do
    Map.new(secrets, fn {name, entry} ->
      {to_string(name), encode_entry(entry)}
    end)
  end

  defp decode_doc(%{"secrets" => secrets} = data) when is_map(secrets) do
    with {:ok, key_check} <- decode_entry(data["key_check"]),
         {:ok, decoded} <- decode_secrets(secrets) do
      {:ok, %{key_check: key_check, secrets: decoded}}
    end
  end

  defp decode_doc(_data), do: {:error, :invalid_store}

  defp decode_entry(nil), do: {:ok, nil}

  defp decode_entry(entry) when is_map(entry) do
    with {:ok, nonce} <- decode64(entry["nonce"]),
         {:ok, ciphertext} <- decode64(entry["ciphertext"]),
         {:ok, tag} <- decode64(entry["tag"]) do
      {:ok,
       %{
         nonce: nonce,
         ciphertext: ciphertext,
         tag: tag,
         updated_at: entry["updated_at"]
       }}
    else
      _other -> {:error, :invalid_store}
    end
  end

  defp decode_entry(_entry), do: {:error, :invalid_store}

  defp decode_secrets(secrets) when is_map(secrets) do
    Enum.reduce_while(secrets, {:ok, %{}}, fn {name, entry}, {:ok, acc} ->
      with true <- is_binary(name),
           {:ok, decoded} <- decode_entry(entry) do
        {:cont, {:ok, Map.put(acc, name, decoded)}}
      else
        _other -> {:halt, {:error, :invalid_store}}
      end
    end)
  end

  defp decode_secrets(_secrets), do: {:error, :invalid_store}

  defp decode64(value) when is_binary(value) do
    case Base.decode64(value) do
      {:ok, bin} -> {:ok, bin}
      :error -> :error
    end
  end

  defp decode64(_value), do: :error
end
