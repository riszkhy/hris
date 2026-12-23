defmodule HrisWeb.OnboardingLiveHelpers do
  @moduledoc """
  Penanganan event tugas onboarding bersama layar HR/Saya/Bawahan
  (FR-15 Sprint 17): complete/skip/reopen/assign diteruskan ke
  konteks `Hris.Onboarding` yang memeriksa otorisasi server-side.
  Mengembalikan `{:ok, pesan}` / `{:error, pesan}`; pemanggil
  me-reload datanya sendiri.
  """

  import HrisWeb.OnboardingComponents, only: [error_message: 1]

  alias Hris.Onboarding

  def task_event("complete_task", %{"task_id" => task_id} = params, user) do
    case Onboarding.complete_task(user, task_id, params["note"]) do
      {:ok, _task} -> {:ok, "Tugas ditandai selesai."}
      {:error, reason} -> {:error, error_message(reason)}
    end
  end

  def task_event("skip_task", %{"task_id" => task_id} = params, user) do
    case Onboarding.skip_task(user, task_id, params["reason"]) do
      {:ok, _task} -> {:ok, "Tugas dilewati dan tercatat di riwayat."}
      {:error, reason} -> {:error, error_message(reason)}
    end
  end

  def task_event("reopen_task", %{"task_id" => task_id} = params, user) do
    case Onboarding.reopen_task(user, task_id, params["reason"]) do
      {:ok, _task} -> {:ok, "Tugas dibuka kembali."}
      {:error, reason} -> {:error, error_message(reason)}
    end
  end

  def task_event("assign_task", %{"task_id" => task_id} = params, user) do
    case Onboarding.assign_task_user(user, task_id, params["user_id"]) do
      {:ok, _task} -> {:ok, "Penunjuk akun tugas diperbarui."}
      {:error, reason} -> {:error, error_message(reason)}
    end
  end

  def task_event(_event, _params, _user), do: {:error, "Aksi tidak dikenal."}
end
