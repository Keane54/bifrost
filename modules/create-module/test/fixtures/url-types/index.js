export const URL_UNPARSEABLE = 2
export const parseURLObject = () => URL_UNPARSEABLE
export const urlHostnameOk = () => false
export const text = value => String(value)
export const structuredClone = value => JSON.parse(JSON.stringify(value))
