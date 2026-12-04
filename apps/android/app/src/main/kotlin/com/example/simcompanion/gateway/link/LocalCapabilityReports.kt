package com.example.simcompanion.gateway.link

import com.example.simcompanion.core.capability.CapabilityAssessment
import com.example.simcompanion.core.capability.CapabilityState
import com.example.simcompanion.protocol.CapabilityReports
import com.example.simcompanion.protocol.v1.CapabilityReport
import com.example.simcompanion.protocol.v1.CapabilityId as WireCapabilityId

/**
 * The gateway's own evaluator results as the reports it sends in `Capabilities` (NEGOTIATION.md
 * step 4). Names match the wire enums one for one (core's enum parity test); rows that do not apply
 * to an Android gateway have no wire state and are left out. A report states what the local checks
 * found, never that a feature works.
 */
object LocalCapabilityReports {
    fun build(assessments: List<CapabilityAssessment>): List<CapabilityReport> =
        CapabilityReports.build(
            assessments
                .filter { it.state != CapabilityState.NOT_APPLICABLE_ON_THIS_DEVICE }
                .mapNotNull { a ->
                    val wire = runCatching { WireCapabilityId.valueOf("CAPABILITY_ID_${a.id.name}") }.getOrNull()
                        ?: return@mapNotNull null
                    CapabilityReports.Entry(wire.number, a.state.name, a.findings)
                },
        )

    /** One log line per report: `SMS_RECEIVE=UNAVAILABLE[feature_missing:telephony_messaging]`. */
    fun describe(reports: List<CapabilityReport>): String =
        reports.joinToString(" ") { r ->
            val e = CapabilityReports.read(r)
            CapabilityReports.idName(e.id) + "=" + e.state + if (e.prerequisites.isEmpty()) "" else e.prerequisites.joinToString(",", "[", "]")
        }
}
