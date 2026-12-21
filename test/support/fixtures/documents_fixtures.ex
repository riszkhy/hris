defmodule Hris.DocumentsFixtures do
  @moduledoc "Test helpers for Hris.Documents (FR-11 Sprint 13)."

  alias Hris.Documents

  def pdf_binary, do: "%PDF-1.7\nisi dokumen uji\n%%EOF"
  def jpeg_binary, do: <<0xFF, 0xD8, 0xFF, 0xE0>> <> "jpeg-uji"
  def png_binary, do: <<0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A>> <> "png-uji"
  def webp_binary, do: "RIFF" <> <<16, 0, 0, 0>> <> "WEBP" <> "webp-uji"

  def pdf_file(filename \\ "dokumen.pdf") do
    %{binary: pdf_binary(), content_type: "application/pdf", filename: filename}
  end

  @doc "Upload dokumen sah lewat konteks (actor harus documents.manage)."
  def document_fixture(actor, employee, attrs \\ %{}, file \\ pdf_file()) do
    attrs = Enum.into(attrs, %{"kind" => "kontrak"})

    {:ok, document} = Documents.upload(actor, employee, attrs, file)
    document
  end

  @doc "User role custom dengan permission tertentu (matriks Sprint 10)."
  def user_with_permissions_fixture(permissions) do
    admin = Hris.EmployeesFixtures.user_with_role_fixture("system_admin")
    slug = "custom_#{System.unique_integer([:positive])}"

    {:ok, role} =
      Hris.Setting.create_role(admin, %{"name" => "Custom #{slug}", "slug" => slug})

    {:ok, _role} = Hris.Setting.set_role_permissions(admin, role, permissions)

    user = Hris.AccountsFixtures.user_fixture()

    {:ok, user} =
      user
      |> Hris.Accounts.User.role_id_changeset(%{role_id: role.id})
      |> Hris.Repo.update()

    Hris.Authorization.preload_user(user)
  end
end
