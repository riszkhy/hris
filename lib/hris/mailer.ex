defmodule Hris.Mailer do
  use Swoosh.Mailer, otp_app: :hris

  @doc """
  Alamat pengirim email (Sprint 12 FR-10): env `MAIL_FROM` dibaca
  `config/runtime.exs` ke `config :hris, :mail_from`, format
  `"HRIS <no-reply@domain>"` atau alamat polos. Kosong = fallback
  alamat bawaan Phoenix sebelumnya. Dipakai email notifikasi dan
  `Hris.Accounts.UserNotifier` supaya pengirimnya satu.
  """
  def from_address do
    case Application.get_env(:hris, :mail_from) do
      value when is_binary(value) -> parse_from(value)
      _ -> {"Hris", "contact@example.com"}
    end
  end

  defp parse_from(value) do
    case Regex.run(~r/^\s*(.+?)\s*<\s*([^<>\s]+)\s*>\s*$/, value) do
      [_, name, email] -> {String.trim(name, "\""), email}
      _ -> {"HRIS", String.trim(value)}
    end
  end
end
