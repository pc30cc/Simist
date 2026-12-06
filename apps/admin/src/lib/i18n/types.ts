import type fa from './fa.ts'

type Widen<T> = { [K in keyof T]: T[K] extends string ? string : Widen<T[K]> }
export type Dict = Widen<typeof fa>
export type Locale = 'fa' | 'en'
