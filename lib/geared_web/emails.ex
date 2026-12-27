defmodule GearedWeb.Emails do
  @moduledoc """
  The HTML of the emails. Each email has one layout:

  - A single column of at most 600 px, made of tables, so classic Outlook
    shows it correctly.
  - Inline styles and a system font stack. Gmail ignores web fonts and
    removes a `<style>` block in some of its apps.
  - A light design that stays readable when Gmail or Outlook inverts the
    colors. Apple Mail and Outlook.com use the dark styles in the head.
  - The logo is the mark from the app icons, on a transparent background.
    Its colors are bright, so it shows on light and dark backgrounds. The
    name next to it is text, so the email reads the same without images.
  """

  use Phoenix.Component

  @font "-apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, Helvetica, Arial, sans-serif"

  @doc "The HTML of an email, as a string."
  def render(template, assigns) do
    assigns
    |> Map.merge(%{base: base_url(), host: host()})
    |> template.()
    |> Phoenix.HTML.Safe.to_iodata()
    |> IO.iodata_to_binary()
  end

  @doc "The public URL of Geared, without a slash at the end."
  def base_url, do: Geared.Instance.base_url()

  @doc "The host of Geared, with the port when it is not the default."
  def host, do: String.replace(base_url(), ~r{^https?://}, "")

  def login(assigns) do
    ~H"""
    <.layout preheader="The link works once, for 15 minutes." base={@base} host={@host}>
      <.heading>Log in to Geared</.heading>
      <.text>
        Click the button to log in to {@host} as <strong style="color:#1b1030;" class="fg">{@email}</strong>.
      </.text>
      <.button url={@url}>Log in to Geared</.button>
      <.small>The link works once, for 15 minutes.</.small>
      <.fallback url={@url} />
      <:footer>
        If you did not ask for this email, ignore it. Nobody can log in without the link.
      </:footer>
    </.layout>
    """
  end

  def invitation(assigns) do
    ~H"""
    <.layout
      preheader="Geared shows what your AI coding agents shipped and what it cost."
      base={@base}
      host={@host}
    >
      <.heading>You are invited to Geared</.heading>
      <.text>
        <strong :if={@inviter} style="color:#1b1030;" class="fg">{@inviter}</strong>
        <span :if={!@inviter}>An admin</span>
        added you to Geared at {@host}. Geared shows what the AI coding agents shipped, what it cost and how much human time it took.
      </.text>
      <.button url={@url}>Accept the invitation</.button>
      <.small>
        The link works once, for 15 minutes. To get a new link, open
        <a href={"#{@base}/users/log-in"} style="color:#6a1fe0;" class="link">{@host}/users/log-in</a>
        and enter your email.
      </.small>
      <.fallback url={@url} />
      <:footer>
        You got this email because an admin of Geared at {@host} added {@email}.
      </:footer>
    </.layout>
    """
  end

  attr :preheader, :string, required: true
  attr :base, :string, required: true
  attr :host, :string, required: true
  slot :inner_block, required: true
  slot :footer, required: true

  defp layout(assigns) do
    assigns = assign(assigns, :font, @font)

    ~H"""
    <!DOCTYPE html>
    <html lang="en" xmlns="http://www.w3.org/1999/xhtml">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <meta name="x-apple-disable-message-reformatting" />
        <meta name="color-scheme" content="light dark" />
        <meta name="supported-color-schemes" content="light dark" />
        <title>Geared</title>
        <style>
          :root { color-scheme: light dark; supported-color-schemes: light dark; }
          @media (max-width: 480px) {
            .card-body { padding: 28px 22px !important; }
          }
          @media (prefers-color-scheme: dark) {
            .page { background-color: #0d0b14 !important; }
            .card { background-color: #16121f !important; border-color: #2e2440 !important; }
            .fg { color: #f2eefc !important; }
            .muted { color: #c8bee0 !important; }
            .link { color: #d2b6ff !important; }
            .rule { border-color: #2e2440 !important; }
            .btn { background-color: #e0007a !important; }
          }
        </style>
      </head>
      <body class="page" style="margin:0;padding:0;background-color:#f5eefc;">
        <div
          lang="en"
          style="display:none;max-height:0;overflow:hidden;opacity:0;mso-hide:all;"
        >
          {@preheader}{String.duplicate("‌ ", 60)}
        </div>
        <table
          role="presentation"
          class="page"
          width="100%"
          cellpadding="0"
          cellspacing="0"
          border="0"
          style="background-color:#f5eefc;"
        >
          <tr>
            <td align="center" style="padding:32px 16px;">
              <table
                role="presentation"
                width="100%"
                cellpadding="0"
                cellspacing="0"
                border="0"
                style={"max-width:600px;font-family:#{@font};"}
              >
                <tr>
                  <td style="padding:0 8px 20px 8px;">
                    <a href={@base} style="text-decoration:none;">
                      <img
                        src={"#{@base}/icon-192.png"}
                        width="28"
                        height="28"
                        alt=""
                        style="display:inline-block;vertical-align:middle;border:0;"
                      />
                      <span
                        class="fg"
                        style="display:inline-block;vertical-align:middle;margin-left:8px;font-size:20px;line-height:28px;font-weight:700;letter-spacing:-0.01em;color:#1b1030;"
                      >Geared</span>
                    </a>
                  </td>
                </tr>
                <tr>
                  <td>
                    <table
                      role="presentation"
                      class="card"
                      width="100%"
                      cellpadding="0"
                      cellspacing="0"
                      border="0"
                      style="background-color:#fefcff;border:1px solid #eadff7;border-radius:12px;border-collapse:separate;overflow:hidden;"
                    >
                      <tr>
                        <td
                          height="4"
                          bgcolor="#d1006f"
                          style="height:4px;line-height:4px;font-size:4px;background-color:#d1006f;background-image:linear-gradient(90deg,#ff2e97,#7b2ff7);"
                        >
                          &nbsp;
                        </td>
                      </tr>
                      <tr>
                        <td class="card-body" lang="en" style="padding:36px 32px;">
                          {render_slot(@inner_block)}
                        </td>
                      </tr>
                    </table>
                  </td>
                </tr>
                <tr>
                  <td
                    class="muted"
                    style="padding:20px 8px 0 8px;font-size:13px;line-height:20px;color:#4f4568;"
                  >
                    <p style="margin:0 0 8px 0;">{render_slot(@footer)}</p>
                    <p style="margin:0;">
                      <a href={@base} class="link" style="color:#6a1fe0;">{@host}</a>
                    </p>
                  </td>
                </tr>
              </table>
            </td>
          </tr>
        </table>
      </body>
    </html>
    """
  end

  slot :inner_block, required: true

  defp heading(assigns) do
    ~H"""
    <h1
      class="fg"
      style="margin:0 0 16px 0;font-size:24px;line-height:32px;font-weight:700;letter-spacing:-0.01em;color:#1b1030;"
    >
      {render_slot(@inner_block)}
    </h1>
    """
  end

  slot :inner_block, required: true

  defp text(assigns) do
    ~H"""
    <p class="muted" style="margin:0 0 24px 0;font-size:16px;line-height:24px;color:#4f4568;">
      {render_slot(@inner_block)}
    </p>
    """
  end

  slot :inner_block, required: true

  defp small(assigns) do
    ~H"""
    <p class="muted" style="margin:0;font-size:14px;line-height:22px;color:#4f4568;">
      {render_slot(@inner_block)}
    </p>
    """
  end

  # A button that works in classic Outlook: the color and the padding are on
  # the table cell. Outlook shows square corners and makes only the text
  # clickable.
  attr :url, :string, required: true
  slot :inner_block, required: true

  defp button(assigns) do
    ~H"""
    <table role="presentation" cellpadding="0" cellspacing="0" border="0" style="margin:0 0 24px 0;">
      <tr>
        <td class="btn" bgcolor="#d1006f" style="background-color:#d1006f;border-radius:8px;">
          <a
            href={@url}
            target="_blank"
            style="display:inline-block;padding:14px 28px;font-size:16px;line-height:20px;font-weight:600;color:#ffffff;text-decoration:none;border-radius:8px;"
          >
            {render_slot(@inner_block)}
          </a>
        </td>
      </tr>
    </table>
    """
  end

  attr :url, :string, required: true

  defp fallback(assigns) do
    ~H"""
    <p
      class="muted rule"
      style="margin:24px 0 0 0;padding-top:20px;border-top:1px solid #eadff7;font-size:13px;line-height:20px;color:#4f4568;"
    >
      If the button does not work, copy this link into your browser:<br />
      <a href={@url} class="link" style="color:#6a1fe0;word-break:break-all;">{@url}</a>
    </p>
    """
  end
end
