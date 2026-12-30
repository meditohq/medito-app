package meditofoundation.medito

import java.time.Duration
import java.time.Instant
import java.time.LocalDateTime
import java.time.ZoneId
import java.time.ZoneOffset
import org.junit.Assert.assertEquals
import org.junit.Test

class HealthConnectSessionRecordTest {
    @Test
    fun eveningSessionKeepsItsLocalDayAndExistingIdentifiers() {
        val start = Instant.parse("2026-12-15T00:05:00Z")
        val end = Instant.parse("2026-12-15T00:15:00Z")
        val notes = "trackId=example-track;fileId=example-recording"
        val clientRecordId = "medito-${end.toEpochMilli()}"

        val record = buildMindfulnessSessionRecord(
            startEpochMs = start.toEpochMilli(),
            endEpochMs = end.toEpochMilli(),
            title = "Body Scan",
            notes = notes,
            clientRecordId = clientRecordId,
            zoneId = ZoneId.of("America/Guayaquil"),
        )

        assertEquals(start, record.startTime)
        assertEquals(end, record.endTime)
        assertEquals(ZoneOffset.ofHours(-5), record.startZoneOffset)
        assertEquals(ZoneOffset.ofHours(-5), record.endZoneOffset)
        assertEquals(
            LocalDateTime.parse("2026-12-14T19:15:00"),
            LocalDateTime.ofInstant(record.endTime, requireNotNull(record.endZoneOffset)),
        )
        assertEquals("Body Scan", record.title)
        assertEquals(notes, record.notes)
        assertEquals(clientRecordId, record.metadata.clientRecordId)
    }

    @Test
    fun daylightSavingChangeUsesTheOffsetAtEachEndpoint() {
        val start = Instant.parse("2027-03-28T00:55:00Z")
        val end = Instant.parse("2027-03-28T01:05:00Z")
        val record = buildMindfulnessSessionRecord(
            startEpochMs = start.toEpochMilli(),
            endEpochMs = end.toEpochMilli(),
            title = null,
            notes = null,
            clientRecordId = null,
            zoneId = ZoneId.of("Europe/Amsterdam"),
        )

        assertEquals(ZoneOffset.ofHours(1), record.startZoneOffset)
        assertEquals(ZoneOffset.ofHours(2), record.endZoneOffset)
        assertEquals(start, record.startTime)
        assertEquals(end, record.endTime)
        assertEquals(Duration.ofMinutes(10), Duration.between(record.startTime, record.endTime))
    }

    @Test
    fun fractionalOffsetPreservesAMidnightCrossing() {
        val start = Instant.parse("2026-12-14T18:10:00Z")
        val end = Instant.parse("2026-12-14T18:20:00Z")
        val record = buildMindfulnessSessionRecord(
            startEpochMs = start.toEpochMilli(),
            endEpochMs = end.toEpochMilli(),
            title = null,
            notes = null,
            clientRecordId = null,
            zoneId = ZoneId.of("Asia/Kathmandu"),
        )

        assertEquals(ZoneOffset.ofHoursMinutes(5, 45), record.startZoneOffset)
        assertEquals(ZoneOffset.ofHoursMinutes(5, 45), record.endZoneOffset)
        assertEquals(
            LocalDateTime.parse("2026-12-14T23:55:00"),
            LocalDateTime.ofInstant(record.startTime, requireNotNull(record.startZoneOffset)),
        )
        assertEquals(
            LocalDateTime.parse("2026-12-15T00:05:00"),
            LocalDateTime.ofInstant(record.endTime, requireNotNull(record.endZoneOffset)),
        )
    }
}
