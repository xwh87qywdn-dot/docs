## About Functions

These are the functions that can be used in your script, and includes various utility functions and functions to interact with your Webhook.site URL.

### Chaining

Functions can be chained directly to a primitive (strings, numbers, arrays).

These two statements are equivalent:

```javascript
'Hello World'.echo()
```

```javascript
echo('Hello World')
```

They can even be chained, for example:

```javascript
'Hello World'.hash('md5').echo() 
```

Furthermore, functions that begin in a type can be referenced without it, for example, when calling the `format` function with the first argument being a string, the language infers that actually the `string_format` function should be used.

```javascript
echo(string_format('hello %s', 'world')) // hello world

'hello %s'.format('world').echo() // hello world
```

Read more about functions in the [reference](/webhookscript/reference.html#functions).

### Custom functions

Define your own functions like this:

```javascript
function sub(a, b) {
    return a - b;
}
```

Read more about functions in the [reference](/webhookscript/reference.html#functions).

## Debugging and output

### echo(...***string*** string)

Adds `string` to script debug output.

When running or testing a script (using the `Alt-R` shortcut in the editor), the output of `echo()` is shown in the **Debug Panel**. Use it to print the return value of any function call.

```javascript
echo('Hello, World!') // Hello, World!

echo(string_format('Result: %s', 42)) // Result: 42

data = json_decode('{"name": "John", "score": 99}')
echo(data['name']) // John
echo(data['score']) // 99
```

Multiple arguments are joined with a space:

```javascript
echo('pi is approximately', 3.14159) // pi is approximately 3.14159
```

### dump(...***any*** value)

Adds `value` as a decoded string to script debug output. Useful for inspecting arrays or complex values returned by functions.

```javascript
arr = json_decode('[1, 2, 3]')
dump(arr)
// [
//     0: 1,
//     1: 2,
//     2: 3
// ]

dump(now()) // (string) 2024-01-01T12:00:00+00:00
```

### dd(...***any*** value)

Stops Custom Action execution and adds `value` to script debug output. Useful for inspecting a value at a specific point in the script without executing the rest of the code.

```javascript
result = hash('hello', 'md5')
dd(result) // 5d41402abc4b2a76b9719d911017c592 — execution stops here
echo('this line is never reached')
```

## Types

### type(***any*** value) : ***string***

Returns the type name of a value, e.g. `"string"`.
