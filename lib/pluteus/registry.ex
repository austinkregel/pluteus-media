defmodule Pluteus.Registry do
  @moduledoc "Reads a seed vocabulary from `priv/registries`."

  @doc "The decoded contents of `priv/registries/<name>.json`."
  @spec read(String.t()) :: map()
  def read(name) do
    key = {__MODULE__, name}

    case :persistent_term.get(key, nil) do
      nil ->
        loaded =
          :pluteus
          |> :code.priv_dir()
          |> Path.join("registries/#{name}.json")
          |> File.read!()
          |> Jason.decode!()

        :persistent_term.put(key, loaded)
        loaded

      loaded ->
        loaded
    end
  end
end
