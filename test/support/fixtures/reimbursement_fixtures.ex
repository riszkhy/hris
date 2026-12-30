defmodule Hris.ReimbursementFixtures do
  @moduledoc "Test helpers for Hris.Reimbursements (FR-24 Sprint 24)."

  alias Hris.Reimbursements

  @doc "Berkas bukti unik per panggilan (hash anti dobel tidak bentrok antar-test)."
  def receipt_file(filename \\ "struk.pdf") do
    %{
      binary: "%PDF-1.7\nstruk uji #{System.unique_integer([:positive])}\n%%EOF",
      content_type: "application/pdf",
      filename: filename
    }
  end

  @doc "Kategori aktif pertama hasil seed (atau buat bila perlu)."
  def category_fixture(attrs \\ %{}) do
    if attrs == %{} do
      Reimbursements.list_categories(active_only: true) |> hd()
    else
      hr = Hris.EmployeesFixtures.user_with_role_fixture("hr")

      {:ok, category} =
        Reimbursements.create_category(
          hr,
          Map.merge(%{"name" => "Kategori #{System.unique_integer([:positive])}"}, attrs)
        )

      category
    end
  end

  @doc """
  Klaim diajukan karyawan sendiri. `attrs` menimpa
  category_id/expense_date/amount/purpose.
  """
  def claim_fixture(actor, employee, attrs \\ %{}, file \\ receipt_file()) do
    category = category_fixture()

    defaults = %{
      "category_id" => category.id,
      "expense_date" => Date.to_iso8601(Hris.Attendance.jakarta_today()),
      "amount" => 150_000,
      "purpose" => "Transport ke pelanggan (data uji)"
    }

    {:ok, claim} =
      Reimbursements.create_claim(actor, employee, Map.merge(defaults, attrs), file)

    claim
  end
end
