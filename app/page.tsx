import Image from "next/image";
import Link from "next/link";
import { Suspense } from "react";
import Table from "../components/table";
import TablePlaceholder from "../components/table-placeholder";
import { fetchCurrencies } from "../lib/currencies";

// https://nextjs.org/docs/app/api-reference/file-conventions/route-segment-config#dynamic
export const dynamic = "force-dynamic";

export default async function Home() {
  const prices = await fetchCurrencies();
  return (
    <main className="relative flex min-h-screen flex-col items-center justify-center">
      <h1 className="py-4 bg-linear-to-br from-black via-cosmos to-moonpay bg-clip-text text-center font-bold tracking-tight text-transparent text-6xl md:text-7xl inline-block">
        LatestPrices
      </h1>
      {prices.kind === "unavailable" ? (
        <div
          role="status"
          className="bg-white/30 p-12 shadow-xl ring-1 ring-gray-900/5 rounded-lg backdrop-blur-lg max-w-xl mx-auto w-full text-center"
        >
          <meta httpEquiv="refresh" content="5" />
          <h2 className="text-xl font-medium">Prices are briefly unavailable</h2>
          <p className="text-sm text-gray-500 mt-2">
            This page will refresh in a few seconds.
          </p>
        </div>
      ) : (
        <Suspense fallback={<TablePlaceholder />}>
          {prices.kind === "stale" && <meta httpEquiv="refresh" content="10" />}
          <Table
            currencies={prices.currencies}
            delayed={prices.kind === "stale"}
            caption={
              prices.kind === "fresh"
                ? `Fetched ${prices.currencies.length} currencies in ${prices.durationMs}ms`
                : `Prices may be delayed. Last updated ${prices.asOf.toISOString().slice(11, 19)} UTC.`
            }
          />
        </Suspense>
      )}
      <p className="font-light text-gray-600 w-full max-w-lg text-center mt-6">
        <Link
          href="https://nextjs.org"
          className="font-medium underline underline-offset-4 hover:text-cosmos transition-colors"
        >
          Next.js
        </Link>{" "}
        demo with{" "}
        <Link
          href="https://prisma.io"
          className="font-medium underline underline-offset-4 hover:text-cosmos transition-colors"
        >
          Prisma
        </Link>{" "}
        as the ORM.
      </p>
      <p className="font-light text-gray-600 w-full max-w-lg text-center mt-2">
        Built with{" "}
        <Link
          href="https://nextjs.org/docs"
          className="font-medium underline underline-offset-4 hover:text-cosmos transition-colors"
        >
          Next.js App Router
        </Link>
        .
      </p>

      <div className="w-full sm:bottom-0 sm:absolute sm:px-20 sm:flex-row py-10 flex flex-col items-center gap-6 justify-between">
        <Link href="https://moonpay.com" className="shrink-0">
          <Image
            src="/moonpay-logo.svg"
            alt="MoonPay Logo"
            width={0}
            height={0}
            sizes="100vw"
            style={{ width: 150, height: "auto" }}
            priority
          />
        </Link>
        <Link
          href="https://github.com/moonpay/devops-challenge"
          className="flex shrink-0 justify-center items-center space-x-2"
        >
          <Image
            src="/github.svg"
            alt="GitHub Logo"
            width={24}
            height={24}
            priority
          />
          <p className="font-light">Source</p>
        </Link>
      </div>
    </main>
  );
}
