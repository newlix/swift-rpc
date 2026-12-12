package app.api

import kotlin.coroutines.Continuation
import kotlin.coroutines.EmptyCoroutineContext
import kotlin.coroutines.startCoroutine
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test

/** The generated client functions, each given a transport that answers at once. */
class ApiClientTest {
    private val sent = mutableListOf<ApiRequest>()

    /** Answers every request with one answer and keeps what it was sent. */
    private fun transport(status: Int, body: String) = ApiTransport { request ->
        sent += request
        ApiResponse(status, body)
    }

    /** The result of a call that never waits, which is all a transport of this file's does. */
    private fun <T> result(call: suspend () -> T): T {
        var result: Result<T>? = null
        call.startCoroutine(Continuation(EmptyCoroutineContext) { result = it })
        return checkNotNull(result) { "the call waited" }.getOrThrow()
    }

    @Test
    fun aPostIsSentAsItsInputsJsonToItsMethodsPathAndItsOutputIsRead() {
        val input = PutNote.Input(note = Note(id = "n1"), shelf = "inbox")
        val output = result { transport(200, """{"shelf":{"name":"inbox"}}""").putNote(input) }
        assertEquals(PutNote.Output(shelf = Shelf(name = "inbox")), output)
        assertEquals(1, sent.size)
        assertEquals(ApiVerb.POST, sent[0].verb)
        assertEquals("v1/PutNote", sent[0].path)
        val body = checkNotNull(sent[0].body) { "the post was sent with no body" }
        assertEquals(input, ApiJson.decodeFromString(PutNote.Input.serializer(), body))
    }

    @Test
    fun aGetIsSentToItsMethodsPathWithNoBody() {
        val output = result { transport(200, """{"url_path":"shelves"}""").listShelves() }
        assertEquals("shelves", output.urlPath)
        assertEquals(listOf(ApiRequest(ApiVerb.GET, "v1/ListShelves", null)), sent)
    }

    @Test
    fun anAnswerOfAnotherStatusThan200IsThrownWithItsStatusAndTheErrorBody() {
        for (status in listOf(404, 204)) {
            val thrown =
                assertThrows(ApiRefused::class.java) {
                    result { transport(status, """{"code":"gone"}""").listShelves() }
                }
            assertEquals("ListShelves", thrown.method)
            assertEquals(status, thrown.status)
            assertEquals(ErrorBody(code = "gone"), thrown.error)
        }
    }

    @Test
    fun anotherStatusWithAJsonObjectThatIsNotTheServersIsRefusedWithNoFieldSet() {
        val thrown =
            assertThrows(ApiRefused::class.java) {
                result { transport(502, """{"error":"bad gateway"}""").listShelves() }
            }
        assertEquals(502, thrown.status)
        assertEquals(ErrorBody(), thrown.error)
    }

    @Test
    fun anotherStatusWhoseBodyIsNoJsonObjectIsThrownAsUnreadableWithTheAnswer() {
        for (body in listOf("a proxy's page", "", "[]", "7", "null", "\"gone\"")) {
            val thrown =
                assertThrows(ApiUnreadableAnswer::class.java) {
                    result { transport(502, body).listShelves() }
                }
            assertEquals("ListShelves", thrown.method)
            assertEquals(ApiResponse(502, body), thrown.response)
        }
    }

    @Test
    fun a200WithATextWhereATimeGoesIsThrownAsUnreadableWithTheAnswer() {
        val answer = """{"shelf":{"top":{"due":"tomorrow"}}}"""
        val thrown =
            assertThrows(ApiUnreadableAnswer::class.java) {
                result { transport(200, answer).putNote(PutNote.Input()) }
            }
        assertEquals(ApiResponse(200, answer), thrown.response)
    }

    @Test
    fun a200WhoseBodyIsNotTheOutputIsThrownAsUnreadableWithTheAnswer() {
        val thrown =
            assertThrows(ApiUnreadableAnswer::class.java) {
                result { transport(200, "a proxy's page").listShelves() }
            }
        assertEquals("ListShelves", thrown.method)
        assertEquals(ApiResponse(200, "a proxy's page"), thrown.response)
    }

    @Test
    fun anInputJsonCannotHoldIsThrownAndNothingIsSent() {
        val heavy = PutDraft.Input(weight = Double.NaN)
        val thrown =
            assertThrows(ApiUnwritableInput::class.java) {
                result { transport(200, "{}").putDraft(heavy) }
            }
        assertEquals("PutDraft", thrown.method)
        assertEquals(emptyList<ApiRequest>(), sent)
    }

    @Test
    fun aMethodWithNoInputIsPostedAnEmptyObjectAndOneWithNoOutputReturnsUnit() {
        val pinged: Unit = result { transport(200, "{}").ping() }
        val dropped: Unit = result { transport(200, "{}").dropNote(DropNote.Input(id = "n1")) }
        assertEquals(pinged, dropped)
        val output = result { transport(200, """{"name":"ann"}""").whoAmI() }
        assertEquals(WhoAmI.Output(name = "ann"), output)
        assertEquals(
            listOf(
                ApiRequest(ApiVerb.POST, "v1/Ping", "{}"),
                ApiRequest(ApiVerb.POST, "v1/DropNote", """{"id":"n1"}"""),
                ApiRequest(ApiVerb.POST, "v1/WhoAmI", "{}"),
            ),
            sent,
        )
    }

    @Test
    fun aMethodWithNoOutputReadsAJsonObjectAndThrowsAnotherBodyAsUnreadable() {
        for (body in listOf("{}", """{"name":"ann"}""")) {
            result { transport(200, body).ping() }
        }
        for (body in listOf("[]", "7", "no JSON", "")) {
            val thrown =
                assertThrows(body, ApiUnreadableAnswer::class.java) {
                    result { transport(200, body).ping() }
                }
            assertEquals("Ping", thrown.method)
            assertEquals(ApiResponse(200, body), thrown.response)
        }
    }

    @Test
    fun whatSendThrowsIsThrownAsItIs() {
        val offline = IllegalStateException("offline")
        val thrown =
            assertThrows(IllegalStateException::class.java) {
                result { ApiTransport { throw offline }.listShelves() }
            }
        assertEquals(offline, thrown)
    }
}
