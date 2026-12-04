defmodule Parcelio.Tracking.ReturnReceipts do
  @moduledoc "Private drop-off evidence attached to an owner's return shipment."
  import Ecto.Query
  alias Parcelio.{Repo, Tracking}
  alias Parcelio.Accounts.User
  alias Parcelio.Tracking.{Parcel, ReturnReceipt}

  @max_bytes 1_048_576

  def choices(scope) do
    scope
    |> owned_returns()
    |> order_by([p], desc: p.id)
    |> select([p], %{id: p.id, name: coalesce(p.name, p.tracking_number)})
    |> Repo.all()
  end

  def stored?(scope, parcel),
    do:
      not is_nil(parcel.return_of_id) and parcel.user_id == scope.user.id and
        Repo.exists?(
          from r in ReturnReceipt,
            where: r.parcel_id == ^parcel.id and r.owner_id == ^scope.user.id
        )

  def read(scope, id) do
    with {:ok, id} when is_integer(id) <- Ecto.Type.cast(:id, id) do
      scope
      |> owned_returns()
      |> join(:inner, [p], r in ReturnReceipt,
        on: r.parcel_id == p.id and r.owner_id == p.user_id
      )
      |> where([p], p.id == ^id)
      |> select([..., r], r.jpeg)
      |> Repo.one()
    else
      _ -> nil
    end
  end

  def save(scope, id, encoded, date)
      when is_binary(encoded) and byte_size(encoded) <= 1_398_104 and is_binary(date) do
    with {:ok, day} <- Date.from_iso8601(date),
         {:ok, <<255, 216, 255, _::binary>> = jpeg} when byte_size(jpeg) in 5..@max_bytes <-
           Base.decode64(encoded),
         true <- binary_part(jpeg, byte_size(jpeg) - 2, 2) == <<255, 217>> do
      result =
        Repo.transact(
          fn ->
            with %Parcel{return_of_id: original} = p when not is_nil(original) <-
                   Tracking.get_owned(scope, id),
                 {:ok, _} <-
                   Repo.insert(
                     %ReturnReceipt{parcel_id: p.id, owner_id: scope.user.id, jpeg: jpeg},
                     on_conflict: {:replace, [:owner_id, :jpeg]},
                     conflict_target: :parcel_id
                   ) do
              p |> Ecto.Changeset.change(handed_over_on: day) |> Repo.update()
            else
              _ -> {:error, :unavailable}
            end
          end,
          mode: :immediate
        )

      if match?({:ok, _}, result), do: Tracking.broadcast(elem(result, 1))
      result
    else
      _ -> {:error, :invalid}
    end
  end

  def save(_, _, _, _), do: {:error, :invalid}

  defp owned_returns(scope) do
    from p in Parcel,
      join: u in User,
      on: u.id == p.user_id,
      where:
        u.id == ^scope.user.id and u.status == :active and not is_nil(p.return_of_id) and
          is_nil(p.leg_of_id)
  end
end
