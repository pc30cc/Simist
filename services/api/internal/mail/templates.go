package mail

import (
	"bytes"
	"fmt"
	htmltpl "html/template"
	"strings"
	texttpl "text/template"
)

// Data fills a template. AppName and Domain come from the settings (D24 item 3), never from code.
type Data struct {
	AppName string
	Domain  string
	Link    string
	Days    int
	Locale  string // fa (default) or en
}

type tpl struct {
	subjectFA, subjectEN string
	bodyFA, bodyEN       []string // paragraphs; the first link paragraph is rendered as a button
	button               [2]string
}

var templates = map[string]tpl{
	"verify": {
		subjectFA: "تأیید ایمیل در {{.AppName}}", subjectEN: "Confirm your email for {{.AppName}}",
		bodyFA: []string{"برای فعال‌شدن حساب {{.AppName}}، نشانی ایمیل خود را تأیید کنید.",
			"این پیوند تا ۴۸ ساعت و فقط یک بار کار می‌کند. اگر شما حسابی نساخته‌اید، این پیام را نادیده بگیرید."},
		bodyEN: []string{"Confirm your email address to activate your {{.AppName}} account.",
			"The link works once, for 48 hours. If you did not sign up, ignore this message."},
		button: [2]string{"تأیید ایمیل", "Confirm email"},
	},
	"reset": {
		subjectFA: "بازنشانی گذرواژهٔ {{.AppName}}", subjectEN: "Reset your {{.AppName}} password",
		bodyFA: []string{"درخواست بازنشانی گذرواژه برای حساب شما ثبت شد.",
			"این پیوند تا یک ساعت و فقط یک بار کار می‌کند و همهٔ نشست‌های فعلی شما را می‌بندد. اگر شما درخواست نداده‌اید، این پیام را نادیده بگیرید."},
		bodyEN: []string{"A password reset was requested for your account.",
			"The link works once, for one hour, and signs out all your sessions. If you did not ask for it, ignore this message."},
		button: [2]string{"تعیین گذرواژهٔ تازه", "Choose a new password"},
	},
	"email_change": {
		subjectFA: "تأیید نشانی ایمیل تازه در {{.AppName}}", subjectEN: "Confirm your new email for {{.AppName}}",
		bodyFA: []string{"برای اینکه این نشانی، ایمیل حساب {{.AppName}} شما شود، آن را تأیید کنید.",
			"این پیوند تا ۲۴ ساعت و فقط یک بار کار می‌کند."},
		bodyEN: []string{"Confirm this address to make it the email of your {{.AppName}} account.",
			"The link works once, for 24 hours."},
		button: [2]string{"تأیید ایمیل تازه", "Confirm new email"},
	},
	"signup_existing": {
		subjectFA: "تلاش برای ساخت حساب با ایمیل شما در {{.AppName}}", subjectEN: "Sign-up attempt with your email at {{.AppName}}",
		bodyFA: []string{"کسی تلاش کرد با این ایمیل حساب تازه‌ای در {{.AppName}} بسازد، اما شما از قبل حساب دارید.",
			"اگر خودتان بودید، از صفحهٔ ورود استفاده کنید یا گذرواژه را بازنشانی کنید. اگر نه، کاری لازم نیست."},
		bodyEN: []string{"Someone tried to create a new {{.AppName}} account with this email, but you already have one.",
			"If it was you, sign in or reset your password. Otherwise nothing needs to be done."},
		button: [2]string{"ورود", "Sign in"},
	},
	"password_changed": {
		subjectFA: "گذرواژهٔ {{.AppName}} شما تغییر کرد", subjectEN: "Your {{.AppName}} password was changed",
		bodyFA: []string{"گذرواژهٔ حساب شما همین حالا تغییر کرد و نشست‌های دیگر بسته شدند.",
			"اگر این کار را شما انجام نداده‌اید، فوراً گذرواژه را بازنشانی کنید و با پشتیبانی تماس بگیرید."},
		bodyEN: []string{"Your account password was just changed and other sessions were signed out.",
			"If this was not you, reset your password now and contact support."},
		button: [2]string{"ورود", "Sign in"},
	},
	"deletion_scheduled": {
		subjectFA: "درخواست حذف حساب {{.AppName}}", subjectEN: "Your {{.AppName}} account deletion request",
		bodyFA: []string{"درخواست حذف حساب شما ثبت شد. حساب پس از {{.Days}} روز حذف می‌شود و تا آن زمان می‌توانید با ورود به حساب، درخواست را لغو کنید.",
			"حذف حساب، اشتراکی را که از فروشگاه برنامه خریده‌اید لغو نمی‌کند؛ آن را از تنظیمات فروشگاه مدیریت کنید. سوابق مالی لازم طبق قانون نگهداری می‌شوند."},
		bodyEN: []string{"Your account deletion request was recorded. The account is deleted after {{.Days}} days; until then you can sign in and cancel it.",
			"Deleting the account does not cancel a subscription bought through an app store; manage that in the store. Required financial records are kept as the law requires."},
		button: [2]string{"مدیریت حساب", "Manage account"},
	},
}

var htmlLayout = htmltpl.Must(htmltpl.New("mail").Parse(`<!doctype html>
<html lang="{{.Lang}}" dir="{{.Dir}}"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width">
<title>{{.Subject}}</title></head>
<body style="margin:0;background:#f5f7f8;font-family:Vazirmatn,Tahoma,Arial,sans-serif;color:#15232b">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="background:#f5f7f8;padding:24px 0">
<tr><td align="center">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="max-width:520px;background:#ffffff;border:1px solid #d9e1e4;border-radius:12px;padding:24px;text-align:{{.Align}}" dir="{{.Dir}}">
<tr><td style="font-size:20px;font-weight:800;color:#0f766e;padding-bottom:12px">{{.AppName}}</td></tr>
{{range .Paragraphs}}<tr><td style="font-size:15px;line-height:1.8;padding:6px 0">{{.}}</td></tr>{{end}}
{{if .Link}}<tr><td style="padding:16px 0"><a href="{{.Link}}" style="display:inline-block;background:#0f766e;color:#ffffff;text-decoration:none;font-weight:700;padding:10px 20px;border-radius:8px">{{.Button}}</a></td></tr>
<tr><td style="font-size:12px;color:#55666f;line-height:1.6;word-break:break-all" dir="ltr">{{.Link}}</td></tr>{{end}}
<tr><td style="font-size:12px;color:#55666f;padding-top:16px;border-top:1px solid #d9e1e4">{{.Footer}}</td></tr>
</table></td></tr></table></body></html>`))

// Render returns the subject, plain text and HTML of a named template.
func Render(name string, d Data) (subject, text, html string, err error) {
	t, ok := templates[name]
	if !ok {
		return "", "", "", fmt.Errorf("unknown mail template %q", name)
	}
	en := d.Locale == "en"
	fill := func(s string) (string, error) {
		x, err := texttpl.New("").Parse(s)
		if err != nil {
			return "", err
		}
		var b bytes.Buffer
		err = x.Execute(&b, d)
		return b.String(), err
	}
	subjSrc, paras, btn := t.subjectFA, t.bodyFA, t.button[0]
	footer := "این پیام خودکار است؛ به آن پاسخ ندهید. " + d.AppName + " — " + d.Domain
	lang, dir, align := "fa", "rtl", "right"
	if en {
		subjSrc, paras, btn = t.subjectEN, t.bodyEN, t.button[1]
		footer = "This is an automatic message; do not reply. " + d.AppName + " — " + d.Domain
		lang, dir, align = "en", "ltr", "left"
	}
	if subject, err = fill(subjSrc); err != nil {
		return
	}
	var filled []string
	for _, p := range paras {
		f, err2 := fill(p)
		if err2 != nil {
			return "", "", "", err2
		}
		filled = append(filled, f)
	}
	var tb strings.Builder
	tb.WriteString(d.AppName + "\n\n")
	for _, p := range filled {
		tb.WriteString(p + "\n\n")
	}
	if d.Link != "" {
		tb.WriteString(btn + ":\n" + d.Link + "\n\n")
	}
	tb.WriteString("— " + footer + "\n")
	var hb bytes.Buffer
	err = htmlLayout.Execute(&hb, map[string]any{"Lang": lang, "Dir": dir, "Align": align, "Subject": subject,
		"AppName": d.AppName, "Paragraphs": filled, "Link": d.Link, "Button": btn, "Footer": footer})
	return subject, tb.String(), hb.String(), err
}

// Templates lists the template names (for tests).
func Templates() []string {
	out := make([]string, 0, len(templates))
	for k := range templates {
		out = append(out, k)
	}
	return out
}
