defmodule Hris.RecruitmentFixtures do
  @moduledoc "Test helpers for Hris.Recruitment (FR-12 Sprint 14)."

  alias Hris.Recruitment

  def hr_user, do: Hris.EmployeesFixtures.user_with_role_fixture("hr")

  def opening_fixture(actor, attrs \\ %{}) do
    attrs =
      Enum.into(attrs, %{
        "title" => "Operator Produksi #{System.unique_integer([:positive])}",
        "headcount" => 2,
        "employment_status" => "tetap",
        "description" => "Mengoperasikan mesin produksi.",
        "qualifications" => "SMA/SMK, sehat jasmani."
      })

    {:ok, opening} = Recruitment.create_opening(actor, attrs)
    opening
  end

  def opened_opening_fixture(actor, attrs \\ %{}) do
    opening = opening_fixture(actor, attrs)
    {:ok, opened} = Recruitment.transition_opening(actor, opening, "dibuka")
    opened
  end

  def applicant_attrs(attrs \\ %{}) do
    unique = System.unique_integer([:positive])

    Enum.into(attrs, %{
      "name" => "Pelamar #{unique}",
      "email" => "pelamar#{unique}@contoh.id",
      "phone" => "081234567890",
      "consent" => "true"
    })
  end

  def cv_file(filename \\ "cv.pdf") do
    %{
      binary: Hris.DocumentsFixtures.pdf_binary(),
      content_type: "application/pdf",
      filename: filename
    }
  end

  def application_fixture(opening, attrs \\ %{}, file \\ cv_file()) do
    {:ok, application} =
      Recruitment.apply_public(opening.id, applicant_attrs(attrs), file)

    application
  end

  @doc "Majukan lamaran tahap demi tahap sampai tahap tujuan."
  def advance_to(actor, application, target) do
    pipeline = Recruitment.pipeline()
    from = Enum.find_index(pipeline, &(&1 == application.stage))
    to = Enum.find_index(pipeline, &(&1 == target))

    Enum.reduce((from + 1)..to//1, application, fn index, current ->
      {:ok, moved} =
        Recruitment.move_stage(actor, current, Enum.at(pipeline, index))

      moved
    end)
  end
end
