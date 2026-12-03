defmodule Kitsulan.FileOnce do
  @moduledoc """
  Файл, который создаётся один раз и больше не меняется: ключ инстанса, ключ LiveKit. В кластере
  ядра (Р342) узлы в общем томе стартуют одновременно — файл создаёт кто-то один, остальные читают
  его: содержимое пишется во временный файл и ставится на место жёсткой ссылкой, которая не
  перезаписывает существующий.
  """

  @doc "Содержимое файла: уже есть — оно, нет — `content`, записанный с правами `mode`."
  @spec read_or_create!(Path.t(), binary(), non_neg_integer()) :: binary()
  def read_or_create!(path, content, mode \\ 0o600) do
    case File.read(path) do
      {:ok, existing} -> existing
      {:error, :enoent} -> create!(path, content, mode)
      {:error, reason} -> raise File.Error, reason: reason, action: "read file", path: path
    end
  end

  defp create!(path, content, mode) do
    File.mkdir_p!(Path.dirname(path))
    tmp = "#{path}.#{System.unique_integer([:positive])}.tmp"
    File.write!(tmp, content)
    File.chmod!(tmp, mode)

    try do
      case :file.make_link(tmp, path) do
        :ok -> content
        {:error, :eexist} -> File.read!(path)
        {:error, reason} -> raise File.Error, reason: reason, action: "link file", path: path
      end
    after
      File.rm(tmp)
    end
  end
end
