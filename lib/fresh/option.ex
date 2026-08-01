defmodule Fresh.Option do
  @moduledoc false

  def backoff_initial(opts), do: Keyword.get(opts, :backoff_initial, 250)

  def resolve_connect_options(opts) do
    case Keyword.get(opts, :connect_options) do
      nil ->
        {:ok, opts}

      callback when is_function(callback, 0) ->
        resolve_connect_options_callback(callback, opts)

      callback ->
        {:error, {:invalid_connect_options_callback, callback}}
    end
  end

  def ping_interval(opts), do: Keyword.get(opts, :ping_interval, 30_000)

  def headers(opts), do: Keyword.get(opts, :headers, [])

  def transport_opts(opts), do: Keyword.get(opts, :transport_opts, [])

  def mint_upgrade_opts(opts), do: Keyword.get(opts, :mint_upgrade_opts, [])

  def proxy(opts), do: Keyword.get(opts, :proxy)

  def proxy_headers(opts), do: Keyword.get(opts, :proxy_headers, [])

  def backoff_max(opts), do: Keyword.get(opts, :backoff_max, 30_000)

  def error_logging(opts), do: Keyword.get(opts, :error_logging, true)

  def info_logging(opts), do: Keyword.get(opts, :info_logging, true)

  def hibernate_after(opts), do: Keyword.get(opts, :hibernate_after, :infinity)

  def name(opts), do: Keyword.get(opts, :name)

  defp resolve_connect_options_callback(callback, opts) do
    case callback.() do
      {:ok, dynamic_opts} when is_list(dynamic_opts) ->
        if Keyword.keyword?(dynamic_opts) do
          {:ok, Keyword.merge(opts, dynamic_opts)}
        else
          {:error, {:invalid_connect_options, dynamic_opts}}
        end

      {:error, _reason} = error ->
        error

      other ->
        {:error, {:invalid_connect_options_return, other}}
    end
  catch
    kind, reason -> {:error, {:connect_options_callback_failed, kind, reason}}
  end
end
