class_name Currencies
extends RefCounted
## ISO 4217 currency codes this app accepts, with their minor-unit exponent
## (number of decimal places). Money is always stored as an int of minor units.

const EXPONENTS := {
	"AED": 2, "ARS": 2, "AUD": 2, "BDT": 2, "BGN": 2, "BHD": 3, "BRL": 2,
	"CAD": 2, "CHF": 2, "CLP": 0, "CNY": 2, "COP": 2, "CZK": 2, "DKK": 2,
	"EGP": 2, "EUR": 2, "GBP": 2, "HKD": 2, "HUF": 2, "IDR": 2, "ILS": 2,
	"INR": 2, "ISK": 0, "JOD": 3, "JPY": 0, "KES": 2, "KRW": 0, "KWD": 3,
	"LKR": 2, "MAD": 2, "MXN": 2, "MYR": 2, "NGN": 2, "NOK": 2, "NZD": 2,
	"OMR": 3, "PEN": 2, "PHP": 2, "PKR": 2, "PLN": 2, "QAR": 2, "RON": 2,
	"RUB": 2, "SAR": 2, "SEK": 2, "SGD": 2, "THB": 2, "TND": 3, "TRY": 2,
	"TWD": 2, "UAH": 2, "USD": 2, "VND": 0, "ZAR": 2,
}

const SYMBOLS := {
	"USD": "$", "EUR": "€", "GBP": "£", "JPY": "¥", "INR": "₹", "KRW": "₩",
	"CNY": "¥", "BRL": "R$", "ILS": "₪", "NGN": "₦", "PHP": "₱", "THB": "฿",
	"TRY": "₺", "UAH": "₴", "VND": "₫", "PLN": "zł", "RUB": "₽",
}


static func is_valid(code: Variant) -> bool:
	return code is String and EXPONENTS.has(code)


static func exponent(code: String) -> int:
	return int(EXPONENTS.get(code, 2))


static func symbol(code: String) -> String:
	return String(SYMBOLS.get(code, code + " "))


static func codes() -> Array:
	var out := EXPONENTS.keys()
	out.sort()
	return out
